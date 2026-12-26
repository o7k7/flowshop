#!/usr/bin/env bash
# Ticket tracker on GitHub Issues (wraps gh). One issue per ticket:
#   status   -> label status:<todo|spec|ready|in-progress|review|done|blocked>; a closed issue is done
#   feature  -> label feature:F01; milestone (M1...) from that feature's row in BRIEF.md
#   owner    -> assignee (claim)
#   deps     -> "Depends on: #3, #5" line at the top of the body
#   history  -> issue comments
# Changes regenerate the status block in shared-specs/BRIEF.md (TICKET_SYNC=0 skips that).
set -euo pipefail

# The project is the git repository Claude (or you) works in.
ROOT="${FLOW_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BRIEF="$ROOT/shared-specs/BRIEF.md"
PROCESS="$ROOT/shared-specs/PROCESS.md"
QUESTIONS="$ROOT/shared-specs/OPEN-QUESTIONS.md"
REFERENCES="$ROOT/shared-specs/REFERENCES.md"
HEALTH="$ROOT/shared-specs/HEALTH.md"
GROWTH="$ROOT/shared-specs/GROWTH.md"
STATUS_FILE="$ROOT/shared-specs/STATUS.md"
STATUSES="todo spec ready in-progress review done blocked"
FEATURE_COLOR=1d76db
cd "$ROOT"

usage() {
  cat >&2 <<EOF
Usage: flow ticket <command>       (tickets are GitHub issues; N = issue number)
  init                         create labels and milestones from BRIEF.md (safe to rerun)
  new "<title>" [--feature F01] [--body-file f] [deps...]   create a ticket (deps: issue numbers)
  list [status] [M1]           number, status, feature, milestone, owner, deps, title (milestone order)
  milestone [M1]               progress per milestone, or one milestone's tickets by state and what is next
  who                          who works on what
  next [spec|implement] [M1]   next ticket to spec and to implement (M1 before M2); with spec or implement
                               the first five candidates with feature, milestone and dependencies
  loop-next [M1] [--answered] [--skip N,M] [--only N,M]  for flow loop: "next<TAB>N<TAB>title<TAB>implement|spec|apply|approve|resume"
                               (your unfinished ticket first, then one whose dependencies are done: ready, or
                               with spec.approval=auto todo, a spec without open questions, or one whose
                               questions the lead answered since it was saved) or "none", up to 4
                               "then" lines the same way, then "waits<TAB>N<TAB>title<TAB>deps" for each
                               one held up by unmerged dependencies; --answered: also a ticket of yours blocked
                               while implementing whose questions were all answered since (resume); --skip:
                               leave these tickets out; --only: only these tickets
  show <N> [--all]            issue with comments (without status changes and earlier reviews; --all: every one)
  approve <N>                  lead sign-off on the spec: spec -> ready (repo admin/maintainer only)
  spec-done <N>                the end of /flow:spec: with spec.approval=auto in .flow/config, a written spec
                               without open questions goes to ready (no lead review); else says who acts next
  claim <N> [--force]          assign to yourself and set in-progress (requires ready)
  set <N> <status>             change status ($STATUSES)
  section <N> <Name> [--file f]  replace the "## Name" body section (stdin without --file)
  section <N> <Name> --out f   write the "## Name" section's text (without its heading) to a new file f, to
                               edit it (refused when f exists: a draft not saved yet is newer than the issue)
  log <N> ["note"] [--file f]  add a comment (stdin without note or --file)
  depends <N> <M>...           ticket N needs tickets M merged first (its spec builds on their code): adds them to
                               its "Depends on:" line, so flow loop and next wait for their merge
  depends <N> --drop <M>...    takes them off that line again
  sync                         regenerate shared-specs/STATUS.md and OPEN-QUESTIONS.md (local files, not in git)
  ask <N> "question"           ask the lead a question on ticket N (becomes Q1, Q2...)
  answer <N> <Qn|Ln|Dn|spec> "text"  answer question Qn, lead point Ln, or the spec's open questions;
                               for decision Dn, "ok" confirms it and any other text changes it
  decide <N> [--researched] "decision (why)"  record a decision the spec left open that later tickets must
                               follow too (becomes D1, D2...; the lead confirms or changes it); --researched:
                               flow loop's answer to a question, found by web research (marked [researched])
  decisions                    every decision: ticket, Dn, proposed/confirmed/changed, text, the lead's answer
  context <N> [--decisions]    the big picture for ticket N: its milestone and feature, the milestone's other
                               tickets, what its dependencies built, other tickets' decisions, and what changed
                               since its spec was approved (--decisions: only the decisions)
  branch <N> [--carry]         switch to the ticket's branch story/N-<slug>, creating it if needed (from the
                               default branch, or from the branch of its one unmerged dependency);
                               refuses with uncommitted changes unless --carry takes them along. Merges the
                               default branch in when the branch lacks commits from it; a conflict only in
                               generated files is resolved by generating them again (flow stack regen), any
                               other undoes the merge, names the conflicting parts and exits 3
  push                         push the current ticket branch (to a fresh branch if its PR is already merged)
  questions [--tsv]            rewrite shared-specs/OPEN-QUESTIONS.md, print how many are open; --tsv: only
                               print what tickets have open for the lead (kind<TAB>N<TAB>title<TAB>text; kinds
                               spec, ask (Qn), lead (Ln), decision (Dn))
  retro [N] ["note"] [--file f]  feedback note on ticket N, or on the "Process feedback" issue
  metrics                      per closed ticket: reviews, change requests, rework, disagreements, days
  retro-notes [--since DATE]   feedback since the last retro in PROCESS.md (input for /flow:retro)
  retro-due                    prints a reminder when RETRO_EVERY (10) tickets closed since the last retro
EOF
  exit 1
}

case "${1:-}" in -h|--help) usage ;; esac
command -v gh >/dev/null 2>&1 ||
  { echo "gh (GitHub CLI) missing. Install it, then run: gh auth login" >&2; exit 1; }

num() {
  local n="${1//[^0-9]/}"
  [[ -n $n ]] || { echo "Bad ticket number: '${1:-}'" >&2; exit 1; }
  echo $((10#$n))
}

status_color() {
  case "$1" in
    todo) echo ededed ;; spec) echo c5def5 ;; ready) echo 0052cc ;; in-progress) echo fbca04 ;;
    review) echo 5319e7 ;; done) echo 0e8a16 ;; *) echo d73a4a ;;
  esac
}

ensure_label() { gh label create "$1" --color "$2" --description "$3" --force >/dev/null; }

ensure_milestone() {
  gh api 'repos/{owner}/{repo}/milestones?state=all&per_page=100' --jq '.[].title' | grep -qxF "$1" ||
    gh api 'repos/{owner}/{repo}/milestones' -f title="$1" >/dev/null
}

# Feature rows of BRIEF.md: id<TAB>name<TAB>milestone.
features_tsv() {
  [[ -f $BRIEF ]] || return 0
  awk -F'|' '
    /^## Features/ { in_f = 1; next }
    /^## / { in_f = 0 }
    in_f && $2 ~ /^ *F[0-9]+ *$/ {
      gsub(/<!--[^>]*-->/, "", $3)  # template placeholders are not names
      for (i = 2; i <= 4; i++) { gsub(/^ +| +$/, "", $i) }
      print $2 "\t" $3 "\t" $4
    }
  ' "$BRIEF"
}

feature_field() { features_tsv | awk -F'\t' -v f="$1" -v c="$2" '$1 == f { print $c; exit }'; }

# jq definitions on an issue body. specq: the items under its "### Open questions" heading, each whole on one
# line ("none" is not one). An item goes on over the lines under it: indented ones (its sub-items too), and
# unindented ones until a blank line. written: the architect wrote its spec (it always ends with
# "### Open questions", `none` when there is none; a new ticket has only the "## Spec" placeholder).
SPEC_JQ='
  def specq_item: if .cur != null and ((.cur | ascii_downcase | test("^([0-9]+[.)]|[-*])\\s+[*_]*none([^a-z]|$)")) | not)
      then .out += [.cur] else . end | .cur = null;
  def specq: gsub("\r"; "") | split("\n") | reduce .[] as $l ({in: false, out: [], ind: null, cur: null, gap: false};
      ($l | sub("\\s+$"; "")) as $t | ($t | sub("^\\s+"; "")) as $s | (($t | length) - ($s | length)) as $i |
      if ($t | test("^#")) then specq_item | .in = ($t | test("^#+ *Open questions")) | .ind = null | .gap = false
      elif (.in | not) then .
      elif $s == "" then .gap = (.cur != null)
      elif ($s | test("^([0-9]+[.)]|[-*])\\s+")) and (.ind == null or $i <= .ind)
      then specq_item | .cur = $s | .ind = (.ind // $i) | .gap = false
      elif .cur != null and ($i > .ind or (.gap | not)) then .cur += " " + $s | .gap = false
      else specq_item | .gap = false end) | specq_item | .out;
  def written: gsub("\r"; "") | split("\n") | any(.[]; test("^#+ *Open questions"));
  def recommended($b): . as $q | ([capture("^(?<k>[0-9]+)[.)]\\s+[*_]*\\[no rules? or numbers?\\]"; "i").k] | first) as $k |
      $k != null and ($q | test("recommended:[*_]*\\s*[^\\s*_]"; "i")) and
      ($b | test("\\(open questions?[^)]*[^0-9]" + $k + "[^0-9]"; "i") | not);
  def answers_pending: ((.body // "") | [capture("<!-- flow: spec saved (?<t>[^ ]+) -->"; "g").t] | last) as $saved |
      ([.comments[]? | select((.body // "") | startswith("Answers to spec questions")) | .createdAt] | max) as $ans |
      $ans != null and ($saved == null or $ans > $saved);'
# answers_pending (of an issue with its comments): the lead posted answers to the spec's questions after the
# spec was last saved (flow ticket section N Spec stamps the time), so the architect has not applied them yet.
# A spec saved before the stamp existed counts any answers as pending: one rerun finds them applied, and saves.
# recommended($b) (of a question of the body $b): flow loop may go on with the architect's recommendation: the
# question is marked "[no rule or number]", has a "Recommended:" answer, and the spec does not leave it open in
# its text (no "(open question N)" marker: something depends on that answer, so it is the lead's or research's).
# With FLOW_TAKE_RECOMMENDED=1 (flow loop with loop.questions=research or recommended) and spec.approval=auto, a
# spec whose open questions are all of that kind does not wait for the lead.
takes_recommended() { [[ ${FLOW_TAKE_RECOMMENDED:-} == 1 && $(spec_approval) == auto ]]; }

# spec.approval=auto in .flow/config: a written spec without open questions is approved by `flow ticket
# spec-done` (the end of /flow:spec, and flow loop), without the lead's review. Any other value: the lead's.
# flow loop reads it once as it starts and passes it on in FLOW_SPEC_APPROVAL, so one run keeps one mode
# while it switches between ticket branches (made from origin's default branch, which may not have it yet).
spec_approval() {
  local v="${FLOW_SPEC_APPROVAL:-}"
  if [[ -z $v ]]; then v=$(sed -n 's/^spec\.approval=//p' "$ROOT/.flow/config" 2>/dev/null | tr -d '\r' | tail -n1); fi
  if [[ $v == auto ]]; then
    echo auto
  else
    echo lead
  fi
}

# All issues: number<TAB>status<TAB>feature<TAB>milestone<TAB>owners<TAB>deps<TAB>title, by number.
# --spec adds <TAB>open spec questions<TAB>1 if the spec is written (else 0)<TAB>the open spec questions flow
# loop does not go on with by itself (all of them, or without the recommended ones: takes_recommended).
issues_tsv() {
  local extra=""
  if [[ ${1:-} == --spec ]]; then
    extra=', ((.body // "") | specq | length | tostring), (if (.body // "") | written then "1" else "0" end),
      ((.body // "") as $b | [$b | specq[] | select('"$(takes_recommended && echo 'recommended($b) | not' || echo true)"')] | length | tostring)'
  fi
  gh issue list --state all --limit 1000 --json number,title,state,labels,assignees,milestone,body --jq "$SPEC_JQ"'
    sort_by(.number)[] | select([.labels[].name] | index("process") | not) |
    [ (.number | tostring),
      (if .state == "CLOSED" then "done"
       else ([.labels[].name | select(startswith("status:")) | ltrimstr("status:")] | first // "todo") end),
      ([.labels[].name | select(startswith("feature:")) | ltrimstr("feature:")] | first // ""),
      (.milestone.title // ""),
      ([.assignees[].login] | join(",")),
      ((.body // "") | [scan("(?m)^Depends on:[^\n]*")] | first // "" | [scan("#([0-9]+)")[]] | join(",")),
      .title'"$extra"'
    ] | @tsv'
}

# spec_state <N>: "<open questions in its spec> <1 if the spec is written, else 0>"
spec_state() {
  gh issue view "$1" --json body --jq "$SPEC_JQ"' (.body // "") | "\(specq | length) \(if written then 1 else 0 end)"'
}

# status<TAB>state<TAB>status labels (comma separated) of one issue.
issue_status() {
  gh issue view "$1" --json state,labels --jq '
    ([.labels[].name | select(startswith("status:"))]) as $l |
    [ (if .state == "CLOSED" then "done" else ($l | first // "status:todo" | ltrimstr("status:")) end),
      .state, ($l | join(",")) ] | @tsv'
}

maybe_sync() { if [[ ${TICKET_SYNC:-1} != 0 ]]; then cmd_sync; fi; }

cmd_init() {
  gh repo view --json nameWithOwner --jq .nameWithOwner >/dev/null 2>&1 || {
    echo "No GitHub repo for $ROOT. Commit, then: gh repo create <name> --private --source . --push" >&2
    exit 1
  }
  local s id name ms
  for s in $STATUSES; do ensure_label "status:$s" "$(status_color "$s")" "Ticket status"; done
  while IFS=$'\037' read -r id name ms; do
    ensure_label "feature:$id" "$FEATURE_COLOR" "${name:0:100}"
    if [[ -n $ms && $ms != M0 ]]; then ensure_milestone "$ms"; fi
  done < <(features_tsv | tr '\t' '\037')
  echo "Labels and milestones ready."
  maybe_sync
}

cmd_new() {
  [[ $# -ge 1 ]] || usage
  local title="$1" feature="" body_file="" deps="" ms url tmp
  shift
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --feature|-f) [[ $# -ge 2 ]] || usage; feature=$(printf '%s' "$2" | tr '[:lower:]' '[:upper:]'); shift 2 ;;
      --body-file) [[ $# -ge 2 ]] || usage; body_file="$2"; shift 2 ;;
      *) deps="${deps:+$deps, }#$(num "$1")"; shift ;;
    esac
  done
  tmp=$(mktemp)
  {
    echo "Depends on: ${deps:--}"
    echo
    if [[ -n $body_file ]]; then
      cat "$body_file"
    else
      printf '## Goal\n_(designer: what player-visible thing this ticket delivers)_\n\n'
      printf '## Acceptance Criteria\n- [ ] _(designer: testable criteria)_\n'
    fi
    printf '\n## Spec\n_(architect fills this via /flow:spec)_\n'
  } >"$tmp"

  ensure_label "status:todo" "$(status_color todo)" "Ticket status"
  local args=(--title "$title" --body-file "$tmp" --label "status:todo")
  if [[ -n $feature ]]; then
    ensure_label "feature:$feature" "$FEATURE_COLOR" "$(feature_field "$feature" 2 | cut -c1-100)"
    args+=(--label "feature:$feature")
    ms=$(feature_field "$feature" 3)
    if [[ -n $ms ]]; then
      ensure_milestone "$ms"
      args+=(--milestone "$ms")
    fi
  fi
  url=$(gh issue create "${args[@]}")
  rm -f "$tmp"
  case "$body_file" in .ticket-drafts/*|"$ROOT"/.ticket-drafts/*) rm -f "$body_file" ;; esac
  echo "#${url##*/} $url"
  maybe_sync
}

cmd_list() {
  local want="" ms=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --milestone|-m) ms=$(printf '%s' "${2:?--milestone needs a name}" | tr m M); shift ;;
      [Mm][0-9]*) ms=$(printf '%s' "$1" | tr m M) ;;
      *) want="$1" ;;
    esac
    shift
  done
  issues_tsv | by_milestone | awk -F'\t' -v want="$want" -v ms="$ms" '
    BEGIN { printf "%-5s %-12s %-5s %-4s %-14s %-12s %s\n", "#", "STATUS", "FEAT", "MS", "OWNER", "DEPS", "TITLE" }
    ms != "" && $4 != ms { next }
    { total++; if ($2 == "done") d++ }
    want == "" || $2 == want {
      printf "%-5s %-12s %-5s %-4s %-14s %-12s %s\n", "#" $1, $2, ($3 ? $3 : "-"), ($4 ? $4 : "-"),
        ($5 ? "@" $5 : "-"), ($6 ? $6 : "-"), $7
    }
    END { printf "-- %d/%d done%s\n", d, total, (ms ? " in " ms : "") }
  '
}

cmd_who() {
  issues_tsv | awk -F'\t' '
    $2 == "in-progress" || $2 == "review" || ($2 == "ready" && $5 != "") {
      printf "%-15s #%-4s %-12s %s\n", ($5 ? "@" $5 : "(nobody)"), $1, $2, $7; n++
    }
    END { if (!n) print "Nobody is working on a ticket." }
  ' | sort
}

# Issues in milestone order (M1, M2, ... then tickets without a milestone), by number within a milestone.
by_milestone() {
  awk -F'\t' '{ k = 9999; if (match($4, /^M[0-9]+/)) k = substr($4, 2, RLENGTH - 1) + 0; print k "\t" $0 }' |
    sort -t "$(printf '\t')" -k1,1n -k2,2n | cut -f2-
}

# next_lines [both|spec|implement] [milestone], reading issues_tsv on stdin, in milestone order.
# Next to implement: unassigned "ready" ticket whose deps are done.
# Next to spec: "todo" ticket whose deps are done or at least ready.
# both: "implement<TAB>#N title" and "spec<TAB>#N title"; spec/implement: up to 5 candidates with details.
next_lines() {
  local kind="${1:-both}" ms="${2:-}"
  by_milestone | awk -F'\t' -v kind="$kind" -v ms="$ms" '
    { n++; id[n] = $1; st[$1] = $2; feat[n] = $3; mst[n] = $4; owner[n] = $5; deps[n] = $6; title[n] = $7 }
    function deps_at_least(i, level,   k, m, d, s) {
      m = split(deps[i], d, ",")
      for (k = 1; k <= m; k++) {
        s = st[d[k]]
        if (level == "done" && s != "done") return 0
        if (level == "ready" && s != "done" && s != "ready" && s != "in-progress" && s != "review") return 0
      }
      return 1
    }
    function info(i,   d) {
      d = deps[i]; gsub(/,/, ", #", d)
      return "#" id[i] " " title[i] "  [" (feat[i] ? feat[i] : "no feature") ", " (mst[i] ? mst[i] : "no milestone") (d ? ", after #" d : "") "]"
    }
    END {
      for (i = 1; i <= n; i++) {
        if (ms != "" && mst[i] != ms) continue
        if (st[id[i]] == "ready" && owner[i] == "" && deps_at_least(i, "done")) impl[++ni] = i
        if (st[id[i]] == "todo" && deps_at_least(i, "ready")) spec[++ns] = i
        else if (st[id[i]] == "todo") waiting[++nw] = i
      }
      if (kind == "both") {
        print "implement\t" (ni ? "#" id[impl[1]] " " title[impl[1]] : "none")
        print "spec\t" (ns ? "#" id[spec[1]] " " title[spec[1]] : "none")
      } else if (kind == "spec") {
        for (k = 1; k <= ns && k <= 5; k++) print (k == 1 ? "next: " : "then: ") info(spec[k])
        if (!ns) print "none" (nw ? " (todo tickets wait for their dependencies, e.g. " info(waiting[1]) ")" : "")
      } else {
        for (k = 1; k <= ni && k <= 5; k++) print (k == 1 ? "next: " : "then: ") info(impl[k])
        if (!ni) print "none"
      }
    }
  '
}

cmd_next() {
  local kind=both ms=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      spec|implement) kind="$1" ;;
      --milestone|-m) ms=$(printf '%s' "${2:?--milestone needs a name}" | tr m M); shift ;;
      [Mm][0-9]*) ms=$(printf '%s' "$1" | tr m M) ;;
      *) usage ;;
    esac
    shift
  done
  if [[ $kind == both ]]; then
    issues_tsv | next_lines both "$ms" | awk -F'\t' -v ms="$ms" '{ printf "Next to %-10s %s%s\n", $1 ":", $2, (ms ? "  (" ms ")" : "") }'
  else
    issues_tsv | next_lines "$kind" "$ms"
  fi
}

# The ticket flow loop works on next, in milestone order: first one of mine that is in progress (a run that
# stopped, e.g. at the usage limit, resumes), then one that is mine or nobody's and whose dependencies are all
# done (merged): a ready one, and with spec.approval=auto also a todo one (the loop writes its spec first), a
# written spec without open questions, or only with ones the architect's recommendation settles
# (takes_recommended) (approved, then implemented), or a spec whose open questions the lead answered after it was
# saved (apply: the architect applies the answers); a spec with other open questions waits for the lead. --skip
# leaves tickets out (what they need is missing on this machine). With --answered, also a ticket of mine blocked while it was being implemented (in-progress ->
# blocked) whose questions the lead has all answered since (resume: the loop sets it ready again, and its spec
# was approved before). The fourth field says which: implement, spec, apply, approve or resume. Then up to 4 more
# ("then") and every one that waits for unmerged dependencies.
cmd_loop_next() {
  local ms="" me answered_opt=0 answered="" all pending="" t skip="" only=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --milestone|-m) ms=$(printf '%s' "${2:?--milestone needs a name}" | tr m M); shift ;;
      [Mm][0-9]*) ms=$(printf '%s' "$1" | tr m M) ;;
      --answered) answered_opt=1 ;;
      --skip) skip="${2:?--skip needs ticket numbers}"; shift ;;
      --only) only="${2:?--only needs ticket numbers}"; shift ;;
      *) usage ;;
    esac
    shift
  done
  me=$(gh api user --jq .login)
  if ((answered_opt)); then
    answered=$(gh issue list --state open --label status:blocked --limit 200 --json number,comments --jq '
      .[] | .number as $n | [.comments[] | {b: (.body | gsub("\r"; "")), t: .createdAt}] as $c |
      ([$c[] | select(.b | test("^status: [^ ]+ -> blocked"))] | last) as $blk |
      [$c[] | .b | capture("^Question (?<id>Q[0-9]+):").id] as $qs |
      [$c[] | .b | capture("^Answer (?<id>Q[0-9]+):").id] as $as |
      ([$c[] | select(.b | test("^Answer Q[0-9]+:")) | .t] | last) as $last |
      select($blk != null and ($blk.b | startswith("status: in-progress -> blocked")) and ($qs | length) > 0
        and $last != null and $last > $blk.t and all($qs[]; . as $q | any($as[]; . == $q))) | $n' 2>/dev/null |
      tr '\n' ',' || true)
  fi
  all=$(issues_tsv --spec)
  if [[ $(spec_approval) == auto ]]; then
    # Written specs waiting on open questions whose answers the lead posted after the spec was saved (the
    # architect has not applied them): their comments, one issue each, only for these few.
    for t in $(printf '%s\n' "$all" | awk -F'\t' -v ms="$ms" '$2 == "spec" && $8 > 0 && $9 == 1 && (ms == "" || $4 == ms) { print $1 }'); do
      if [[ $(gh issue view "$t" --json body,comments --jq "$SPEC_JQ"' if answers_pending then "y" else "" end' 2>/dev/null) == y ]]; then
        pending="$pending$t,"
      fi
    done
  fi
  { [[ -z $all ]] || printf '%s\n' "$all"; } | by_milestone | awk -F'\t' -v ms="$ms" -v me="$me" -v auto="$(spec_approval)" \
    -v answered=",$answered" -v pending=",$pending" -v skip=",$skip," -v only=",$only," '
    { n++; id[n] = $1; st[$1] = $2; mst[n] = $4; owner[n] = $5; deps[n] = $6; title[n] = $7; q[n] = $8; wr[n] = $9
      lead[n] = $10 }
    function mine(i) { return index("," owner[i] ",", "," me ",") > 0 }
    function open_deps(i,   k, m, d, out) {
      m = split(deps[i], d, ",")
      for (k = 1; k <= m; k++) if (st[d[k]] != "done") out = out (out ? ", " : "") "#" d[k] " (" (st[d[k]] ? st[d[k]] : "unknown") ")"
      return out
    }
    function inms(i) { return (ms == "" || mst[i] == ms) && !index(skip, "," id[i] ",") && (only == ",," || index(only, "," id[i] ",")) }
    function action(i,   s) { # what the loop does with ticket i ("" = nothing)
      s = st[id[i]]
      if (!inms(i) || (owner[i] != "" && !mine(i))) return ""
      if (s == "ready") return "implement"
      if (s == "blocked" && mine(i) && index(answered, "," id[i] ",")) return "resume"
      if (auto != "auto") return ""
      if (s == "todo") return "spec"
      if (s == "spec" && q[i] == 0) return (wr[i] ? "approve" : "spec")
      if (s == "spec" && wr[i] && index(pending, "," id[i] ",")) return "apply"
      if (s == "spec" && wr[i] && lead[i] == 0) return "approve"
      return ""
    }
    END {
      for (i = 1; i <= n && !pick; i++) if (inms(i) && st[id[i]] == "in-progress" && mine(i)) { pick = i; act = "implement" }
      for (i = 1; i <= n; i++) {
        if (i == pick || (a = action(i)) == "") continue
        if ((w = open_deps(i)) != "") waits = waits "waits\t" id[i] "\t" title[i] "\t" w "\n"
        else if (!pick) { pick = i; act = a }
        else if (++nt <= 4) thens = thens "then\t" id[i] "\t" title[i] "\t" a "\n"
      }
      print (pick ? "next\t" id[pick] "\t" title[pick] "\t" act : "none")
      printf "%s%s", thens, waits
    }'
}

# One line per milestone (no argument), or one milestone's tickets grouped by state with what is next.
cmd_milestone() {
  [[ $# -le 1 ]] || usage
  local ms tmp
  ms=$(printf '%s' "${1:-}" | tr m M)
  tmp=$(mktemp)
  issues_tsv >"$tmp"
  if [[ -z $ms ]]; then
    awk -F'\t' '
      function bar(d, t,   k, s) { s = ""; for (k = 0; k < 20; k++) s = s (t && k < int(20 * d / t + 0.5) ? "#" : "-"); return "[" s "]" }
      { m = ($4 ? $4 : "(none)"); t[m]++; c[m, $2]++; if (!(m in seen)) { seen[m] = 1; ms[++n] = m } }
      END {
        for (i = 1; i <= n; i++) {
          m = ms[i]; open = ""
          split("in-progress review ready spec todo blocked", order, " ")
          for (k = 1; k <= 6; k++) if (c[m, order[k]]) open = open (open ? ", " : "") c[m, order[k]] " " order[k]
          key = 9999; if (match(m, /^M[0-9]+/)) key = substr(m, 2, RLENGTH - 1) + 0
          printf "%d\t%-8s %3d/%-3d %s %3d%%  %s\n", key, m, c[m, "done"], t[m], bar(c[m, "done"], t[m]), int(100 * c[m, "done"] / t[m]), (open ? open : "all done")
        }
      }' "$tmp" | sort -n | cut -f2-
    [[ -s $tmp ]] || echo "No tickets yet."
    echo "One milestone in detail: flow ticket milestone M1"
    rm -f "$tmp"
    return
  fi
  awk -F'\t' -v ms="$ms" '
    $4 == ms { t++; if ($2 == "done") d++; line[$2] = line[$2] sprintf("  #%-4s %s%s\n", $1, $7, ($5 ? "  @" $5 : "")); cnt[$2]++ }
    END {
      if (!t) { print ms ": no tickets"; exit }
      printf "%s: %d/%d tickets done (%d%%)\n", ms, d, t, int(100 * d / t)
      split("in-progress review ready spec blocked todo", order, " ")
      split("In progress|In review|Ready to implement (spec approved)|Spec (waiting for approval or answers)|Blocked|Todo (needs a spec)", head, "|")
      for (k = 1; k <= 6; k++) if (cnt[order[k]]) { print ""; print head[k] ":"; printf "%s", line[order[k]] }
      if (d) { print ""; print "Done: " d }
    }' "$tmp"
  features_tsv | awk -F'\t' -v ms="$ms" 'NR == FNR { if ($3 == ms) { n++; fid[n] = $1; fname[n] = $2 }; next }
    { has[$3] = 1 }
    END { for (i = 1; i <= n; i++) if (!has[fid[i]]) out = out sprintf("  %s %s\n", fid[i], (fname[i] != "" ? fname[i] : "(no name in BRIEF.md yet)"))
          if (out) { print ""; printf "Features of %s with no ticket yet (/flow:plan %s):\n%s", ms, ms, out } }' - "$tmp"
  echo
  next_lines both "$ms" <"$tmp" | awk -F'\t' '{ printf "Next to %-10s %s\n", $1 ":", $2 }'
  rm -f "$tmp"
}

# Title, status line, body and every comment. --json is used because "gh issue view --comments"
# prints only the comments when stdout is not a terminal (as inside Claude Code).
# Everyone who reads a ticket (dev, architect, reviewer) pays for its comments in tokens, so by default
# show leaves out the "status: a -> b" comments of set and every review but the latest; --all keeps them.
cmd_show() {
  local a all=0 args=()
  for a in "$@"; do
    if [[ $a == --all ]]; then all=1; else args+=("$a"); fi
  done
  [[ ${#args[@]} -eq 1 ]] || usage
  gh issue view "$(num "${args[0]}")" --json number,title,state,labels,assignees,milestone,body,comments --jq '
    def status_change: .body | test("^status: [^ \n]+ -> [^ \n]+\\s*$");
    def review: .body | startswith("### Review (");
    .comments as $cs |
    (if '"$all"' == 1 then $cs else
      [$cs[] | select(status_change | not)] as $c |
      ([$c | to_entries[] | select(.value | review) | .key] | last) as $last |
      [$c | to_entries[] | select((.value | review | not) or .key == $last) | .value]
     end) as $shown |
    "#\(.number) \(.title)",
    "state: \(.state)  labels: \([.labels[].name] | join(", "))  assignees: \([.assignees[].login] | join(", "))  milestone: \(.milestone.title // "-")",
    "",
    (.body // ""),
    "",
    ($shown[] | "--- comment by @\(.author.login) at \(.createdAt)\n\(.body)\n"),
    ((($cs | length) - ($shown | length)) as $hidden |
     if $hidden > 0 then "(\($hidden) status changes and earlier reviews not shown: flow ticket show \(.number) --all)" else empty end)'
}

cmd_set() {
  [[ $# -eq 2 ]] || usage
  local n st="$2" info old state labels l
  n=$(num "$1")
  [[ " $STATUSES " == *" $st "* ]] || { echo "Bad status '$st'. Use: $STATUSES" >&2; exit 1; }
  info=$(issue_status "$n")
  IFS=$'\t' read -r old state labels <<<"$info"
  local args=(--add-label "status:$st")
  for l in ${labels//,/ }; do
    [[ $l == "status:$st" ]] || args+=(--remove-label "$l")
  done
  ensure_label "status:$st" "$(status_color "$st")" "Ticket status"
  gh issue edit "$n" "${args[@]}" >/dev/null
  if [[ $st == done && $state == OPEN ]]; then gh issue close "$n" >/dev/null; fi
  if [[ $st != done && $state == CLOSED ]]; then gh issue reopen "$n" >/dev/null; fi
  gh issue comment "$n" --body "status: $old -> $st" >/dev/null
  echo "#$n: $old -> $st"
  maybe_sync
}

cmd_approve() {
  [[ $# -eq 1 ]] || usage
  local n old
  n=$(num "$1")
  old=$(issue_status "$n" | cut -f1)
  [[ $old == spec ]] || { echo "#$n is '$old'; only a ticket in 'spec' (spec written) can be approved." >&2; exit 1; }
  # Numbered or bulleted items under "### Open questions" (other than "none") block the approval.
  local open
  open=$(spec_state "$n")
  open=${open%% *}
  if (( open > 0 )); then
    echo "#$n still has $open open question(s) in its spec. Answer them in an issue comment, run /flow:spec $n again, then approve." >&2
    exit 1
  fi
  # The lead is whoever administers or maintains the repo; devs have write access.
  case "$(gh repo view --json viewerPermission --jq .viewerPermission)" in
    ADMIN|MAINTAIN) ;;
    *) echo "Only the lead (repo admin or maintainer) approves specs. Ask them to review #$n." >&2; exit 1 ;;
  esac
  cmd_set "$n" ready
}

# The end of /flow:spec (and of a spec flow loop wrote): with spec.approval=auto a written spec without open
# questions is approved here, noted on the issue as not reviewed by the lead; otherwise it says who acts next.
cmd_spec_done() {
  [[ $# -eq 1 ]] || usage
  local n st state open written
  n=$(num "$1")
  st=$(issue_status "$n" | cut -f1)
  [[ $st == spec ]] || { echo "#$n is '$st'; spec-done is for a ticket in 'spec'." >&2; exit 1; }
  state=$(spec_state "$n")
  open=${state%% *} written=${state##* }
  if [[ $written != 1 ]]; then
    echo "#$n has no written spec (no \"### Open questions\" part, which the architect always writes): run /flow:spec $n." >&2
    exit 1
  fi
  if (( open > 0 )) && takes_recommended && take_recommended "$n"; then
    state=$(spec_state "$n")
    open=${state%% *}
  fi
  if (( open > 0 )); then
    echo "#$n: the spec has $open open question(s) for the lead: /flow:answer $n spec \"1) ... 2) ...\", then /flow:spec $n again."
  elif [[ $(spec_approval) != auto ]]; then
    echo "#$n: spec written. The lead reviews it on the issue and runs /flow:approve $n."
  else
    gh issue comment "$n" --body "Spec approved automatically (spec.approval=auto in .flow/config): the lead has not reviewed it." >/dev/null
    cmd_set "$n" ready
  fi
}

# take_recommended <N>: when every open question of N's spec is one flow loop may go on with (recommended, above)
# and the lead posted no answers the architect has yet to apply: each recommendation becomes a [recommended]
# decision (the lead confirms or changes it), and the questions move to "### Recommended answers" with their
# decisions' ids. False, changing nothing, when there is another question: then the lead answers them all.
take_recommended() {
  local n="$1" tmp k text id note="" ids=""
  tmp=$(mktemp -d)
  gh issue view "$n" --json body,comments --jq "$SPEC_JQ"'
    (.body // "") as $b | ($b | specq) as $q |
    if answers_pending or any($q[]; recommended($b) | not) then empty else $q[] |
      [capture("^(?<k>[0-9]+)").k,
       (sub("^[0-9]+[.)]\\s+[*_]*\\[[^\\]]*\\][*_]*\\s*"; "") | sub("\\s*[*_]*recommended:[*_]*\\s*"; " -> "; "i"))] | @tsv end' >"$tmp/taken"
  gh issue view "$n" --json body --jq .body >"$tmp/body"
  section_get Spec <"$tmp/body" >"$tmp/old" || true
  if [[ ! -s $tmp/taken ]] || ! grep -qE '^#+ *Open questions' "$tmp/old"; then rm -rf "$tmp"; return 1; fi
  # The decisions it has: a run that stopped halfway recorded some already.
  gh issue view "$n" --json comments --jq '.comments[].body | gsub("\r"; "") |
    capture("^Decision (?<id>D[0-9]+): \\[recommended\\] (?<d>[^\n]*)") | [.id, .d] | @tsv' >"$tmp/have"
  while IFS=$'\t' read -r k text <&3; do
    id=$(TEXT="$text" awk -F'\t' '$2 == ENVIRON["TEXT"] { print $1; exit }' "$tmp/have")
    if [[ -z $id ]]; then
      id=$(TICKET_SYNC=0 cmd_decide "$n" "[recommended] $text" | grep -oE 'D[0-9]+' | head -n1) || id=""
    fi
    if [[ -z $id ]]; then echo "#$n: could not record a decision (GitHub)." >&2; rm -rf "$tmp"; return 1; fi
    note="$note${note:+, }$k is $id"
    ids="$ids${ids:+, }$id"
  done 3<"$tmp/taken"
  awk -v note="No rule or number depends on these, so flow loop went on with the architect's recommendations: $note. The lead confirms or changes them." '
    /^#+ *Open questions/ && !h { match($0, /^#+/); h = substr($0, 1, RLENGTH); print h " Recommended answers"; print note; print ""; in_q = 1; next }
    in_q && /^#/ { print h " Open questions"; print "none"; print ""; in_q = 0 }
    { print }
    END { if (in_q) { print ""; print h " Open questions"; print "none" } }' "$tmp/old" >"$tmp/spec"
  cmd_section "$n" Spec --file "$tmp/spec" >/dev/null
  rm -rf "$tmp"
  echo "#$n: no rule or number depends on the spec's open question(s): went on with the architect's recommendation ($ids: the lead confirms or changes it)"
}

cmd_claim() {
  [[ $# -ge 1 ]] || usage
  local n force=0 owners me st
  n=$(num "$1")
  if [[ ${2:-} == --force ]]; then force=1; fi
  st=$(issue_status "$n" | cut -f1)
  if [[ $st != ready && $st != in-progress && $force -eq 0 ]]; then
    echo "#$n is '$st'. Only 'ready' tickets (spec approved: flow ticket approve $n) can be claimed." >&2
    exit 1
  fi
  owners=$(gh issue view "$n" --json assignees --jq '[.assignees[].login] | join(",")')
  me=$(gh api user --jq .login)
  if [[ -n $owners && ",$owners," != *",$me,"* && $force -eq 0 ]]; then
    echo "#$n is assigned to @$owners. Use --force to take it over." >&2
    exit 1
  fi
  gh issue edit "$n" --add-assignee @me >/dev/null
  echo "#$n assigned to @$me"
  if [[ $st != in-progress ]]; then cmd_set "$n" in-progress; fi
}

# section_awk <name> <content file|-> < body: the body with every "## <name>" section (up to the next "## "
# heading) replaced by one, at the place of the first; appended when there is none. The heading matches
# whatever its case, spacing or closing #s, and headings inside ``` code blocks do not count. A heading of
# the same name at the top of the new content is dropped: the command writes it. With content "-" it only
# counts the sections of that name.
section_awk() {
  awk -v name="$1" -v content="$2" '
    function key(s) { s = tolower(s); sub(/^##[ \t]+/, "", s); sub(/[ \t#]+$/, "", s); gsub(/[ \t]+/, " ", s); return s }
    function emit(   l, top) {
      print "## " name; top = 1
      while ((getline l < content) > 0) {
        sub(/\r$/, "", l)
        if (top && l ~ /^[ \t]*$/) continue
        if (top && l ~ /^##[ \t]/ && key(l) == want) { top = 0; continue }
        top = 0; print l
      }
      print ""; done = 1
    }
    BEGIN { want = key("## " name) }
    { sub(/\r$/, "") }
    /^[ \t]*(```|~~~)/ { fence = !fence }
    !fence && /^##[ \t]/ {
      if (key($0) == want) { found++; if (content != "-" && !done) emit(); skip = 1; next }
      skip = 0
    }
    content == "-" { next }
    !skip { print }
    END { if (content == "-") print found + 0; else if (!done) { print ""; emit() } }
  '
}

# section_get <name> < body: the text of the first "## <name>" section, without its heading, the blank lines
# around it and the spec's saved stamp (up to the next "## " heading outside ``` blocks); exit 1 when there is none.
section_get() {
  awk -v name="$1" '
    function key(s) { s = tolower(s); sub(/^##[ \t]+/, "", s); sub(/[ \t#]+$/, "", s); gsub(/[ \t]+/, " ", s); return s }
    BEGIN { want = key("## " name) }
    { sub(/\r$/, "") }
    /^[ \t]*(```|~~~)/ { fence = !fence }
    !fence && /^##[ \t]/ {
      if (in_s) exit
      if (key($0) == want) { found = 1; in_s = 1; next }
    }
    in_s && /^<!-- flow: spec saved [^ ]+ -->$/ { next }
    in_s && /^[ \t]*$/ { if (text) blanks++; next }
    in_s { while (blanks > 0) { print ""; blanks-- }; text = 1; print }
    END { exit !found }
  '
}

# small_spec_lines < spec: the lines of a spec that starts with "Size: small", without blank lines and the parts
# whose length the architect does not choose (prerequisites, questions); nothing for any other spec.
SMALL_SPEC_LINES=40
small_spec_lines() {
  awk '
    /^[ \t\r]*$/ { next }
    !seen++ { if (tolower($0) !~ /^[*_]*size:[*_]* *small/) exit; small = 1 }
    /^#+ / { h = tolower($0); skip = h ~ /^#+ *(prerequisites|recommended answers|open questions)/ }
    !skip { n++ }
    END { if (small) print n }'
}

cmd_section() {
  [[ $# -ge 2 ]] || usage
  local n name="$2" file="" tmp count stamp last
  n=$(num "$1")
  shift 2
  if [[ ${1:-} == --out ]]; then
    file="${2:?--out needs a path}"
    if [[ -e $file ]]; then
      echo "$file exists already: a draft not saved yet is newer than the issue. Edit it, or remove it first." >&2
      exit 1
    fi
    tmp=$(mktemp -d)
    gh issue view "$n" --json body --jq .body >"$tmp/body"
    if ! section_get "$name" <"$tmp/body" >"$tmp/out"; then
      rm -rf "$tmp"
      echo "#$n has no '## $name' section." >&2
      exit 1
    fi
    mkdir -p "$(dirname "$file")"
    mv "$tmp/out" "$file"
    rm -rf "$tmp"
    echo "#$n: '## $name' written to $file"
    return
  fi
  if [[ ${1:-} == --file ]]; then file="${2:?--file needs a path}"; fi
  [[ -z $file || -f $file ]] || { echo "No such file: $file" >&2; exit 1; }
  [[ $name =~ [^[:space:]] ]] || { echo "Empty section name" >&2; exit 1; }
  tmp=$(mktemp -d)
  if [[ -n $file ]]; then cp "$file" "$tmp/content"; else cat >"$tmp/content"; fi
  # A spec the architect calls small stays small (agents/architect.md).
  if [[ $(tr '[:upper:]' '[:lower:]' <<<"$name" | tr -d '[:space:]') == spec ]]; then
    count=$(small_spec_lines <"$tmp/content")
    if [[ -n $count ]] && ((count > SMALL_SPEC_LINES)); then
      echo "#$n: the spec says \"Size: small\" but has $count lines (at most $SMALL_SPEC_LINES, without blank lines, prerequisites and questions)." >&2
      echo "Cut what the code or the docs already say, never a rule or a question. If the ticket is bigger than it looked," >&2
      echo "take the Size line out and write the full spec. Nothing changed.${file:+ The draft is still in $file.}" >&2
      rm -rf "$tmp"
      exit 1
    fi
  fi
  # A spec carries the time it was saved (an HTML comment, not shown on GitHub): flow ticket context compares
  # what changed since then, before the spec is approved.
  if [[ $(tr '[:upper:]' '[:lower:]' <<<"$name" | tr -d '[:space:]') == spec ]]; then
    grep -v '^<!-- flow: spec saved [^ ]* -->$' "$tmp/content" >"$tmp/stamped" || true
    # Never before the issue's last comment (GitHub's clock): answers the architect has just applied must not
    # look newer than the spec on a machine whose clock is behind.
    stamp=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    last=$(gh issue view "$n" --json comments --jq '[.comments[].createdAt] | max // ""' 2>/dev/null || true)
    if [[ $last =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$ && $last > $stamp ]]; then stamp=$last; fi
    printf '\n<!-- flow: spec saved %s -->\n' "$stamp" >>"$tmp/stamped"
    mv "$tmp/stamped" "$tmp/content"
  fi
  gh issue view "$n" --json body --jq .body >"$tmp/body"
  section_awk "$name" "$tmp/content" <"$tmp/body" >"$tmp/new"
  count=$(section_awk "$name" - <"$tmp/new")
  if [[ $count != 1 ]]; then
    echo "#$n: the new body would have $count '## $name' headings (the content has one of its own further" >&2
    echo "down?). Nothing changed.${file:+ The draft is still in $file.}" >&2
    rm -rf "$tmp"
    exit 1
  fi
  gh issue edit "$n" --body-file "$tmp/new" >/dev/null
  # Read it back: another edit at the same time, or a body GitHub changed, would show here.
  gh issue view "$n" --json body --jq .body >"$tmp/check"
  count=$(section_awk "$name" - <"$tmp/check")
  rm -rf "$tmp"
  if [[ $count != 1 ]]; then
    echo "#$n: after the update the issue has $count '## $name' headings, not 1. Check it: flow ticket show $n." >&2
    echo "${file:+The draft is still in $file.}" >&2
    exit 1
  fi
  echo "#$n: updated '## $name'"
  case "$file" in
    .ticket-drafts/*|"$ROOT"/.ticket-drafts/*) rm -f "$file"; echo "(draft $file removed: the section is in the issue)" ;;
  esac
}

# depends <N> <M>...: ticket N needs tickets M merged first (found by its spec: it builds on their code). Adds
# them to its "Depends on:" line, so flow loop and flow ticket next wait for their merge. Refuses N itself and a
# ticket that depends on N already (directly or through others): neither could ever start. depends <N> --drop
# <M>...: takes them off the line again (one added that N does not need). Each change is noted on the ticket.
cmd_depends() {
  [[ $# -ge 2 ]] || usage
  local n m all add=() drop=() cur=() d new=() tmp line old added="" dropped="" keep
  n=$(num "$1")
  shift
  if [[ " $* " == *" --drop "* ]]; then
    for m in "$@"; do [[ $m == --drop ]] || drop+=("$(num "$m")"); done
    [[ -n ${drop[*]-} ]] || usage
  fi
  all=$(issues_tsv)
  if ! printf '%s\n' "$all" | cut -f1 | grep -qx "$n"; then echo "There is no ticket #$n." >&2; exit 1; fi
  if [[ -z ${drop[*]-} ]]; then
    for m in "$@"; do
      m=$(num "$m")
      if [[ $m == "$n" ]]; then echo "#$n cannot depend on itself." >&2; exit 1; fi
      if ! printf '%s\n' "$all" | cut -f1 | grep -qx "$m"; then echo "There is no ticket #$m." >&2; exit 1; fi
      # #m depends on #n already (a path m -> ... -> n): each would wait for the other.
      if printf '%s\n' "$all" | awk -F'\t' -v from="$m" -v to="$n" '{ d[$1] = $6 }
        END { q[1] = from; seen[from] = 1; h = 1; t = 1
          while (h <= t) { x = q[h++]; if (x == to) exit 0
            k = split(d[x], a, ","); for (i = 1; i <= k; i++) if (!(a[i] in seen)) { seen[a[i]] = 1; q[++t] = a[i] } }
          exit 1 }'; then
        echo "#$n cannot depend on #$m: #$m depends on #$n already, so each would wait for the other." >&2
        exit 1
      fi
      add+=("$m")
    done
  fi
  tmp=$(mktemp -d)
  gh issue view "$n" --json body --jq '.body // ""' | tr -d '\r' >"$tmp/body"
  while IFS= read -r d; do [[ -n $d ]] && cur+=("$d"); done < <(grep -m1 '^Depends on:' "$tmp/body" | grep -oE '#[0-9]+' | tr -d '#')
  old=$(grep -m1 '^Depends on:' "$tmp/body" | sed 's/[[:space:]]*$//') || old=""
  if [[ -n ${drop[*]-} ]]; then
    for m in ${cur[@]+"${cur[@]}"}; do
      if [[ " ${drop[*]} " == *" $m "* ]]; then dropped="${dropped:+$dropped, }#$m"; else new+=("$m"); fi
    done
    if [[ -z $dropped ]]; then
      rm -rf "$tmp"
      echo "#$n: does not depend on $(printf '#%s, ' "${drop[@]}" | sed 's/, $//') (nothing changed)"
      return 0
    fi
    # Each number with what follows it up to the next one ("#3 (the save system)") goes, the rest stays.
    line=$(LINE="$old" DROP=" ${drop[*]} " awk 'BEGIN {
      s = ENVIRON["LINE"]; sub(/^Depends on:[ \t]*/, "", s); d = ENVIRON["DROP"]
      match(s, /#[0-9]+/); pre = substr(s, 1, RSTART - 1); r = substr(s, RSTART); out = ""
      while (r != "") {
        match(r, /^#[0-9]+/); num = substr(r, 2, RLENGTH - 1); rest = substr(r, RLENGTH + 1)
        if (match(rest, /#[0-9]+/)) { item = "#" num substr(rest, 1, RSTART - 1); r = substr(rest, RSTART) }
        else { item = "#" num rest; r = "" }
        sub(/[, \t]+$/, "", item)
        if (index(d, " " num " ") == 0) out = out (out == "" ? "" : ", ") item
      }
      print "Depends on: " (out == "" ? "-" : pre out) }')
  else
    new=(${cur[@]+"${cur[@]}"})
    for m in "${add[@]}"; do
      if [[ " ${new[*]-} " != *" $m "* ]]; then new+=("$m"); added="${added:+$added, }#$m"; fi
    done
    if [[ -z $added ]]; then
      rm -rf "$tmp"
      echo "#$n: depends on $(printf '#%s, ' "${new[@]}" | sed 's/, $//') already (nothing changed)"
      return 0
    fi
    # The new ones go at the end of the line, so what the lead wrote there stays ("#3 (the save system)").
    if [[ -n ${cur[*]-} ]]; then line="$old, $added"; else line="Depends on: $added"; fi
  fi
  if [[ -n $old ]]; then
    LINE="$line" awk '!done && /^Depends on:/ { print ENVIRON["LINE"]; done = 1; next } { print }' "$tmp/body" >"$tmp/new"
  else
    { printf '%s\n\n' "$line"; cat "$tmp/body"; } >"$tmp/new"
  fi
  gh issue edit "$n" --body-file "$tmp/new" >/dev/null
  rm -rf "$tmp"
  keep=""
  if [[ -n ${new[*]-} ]]; then keep=$(printf '#%s, ' "${new[@]}" | sed 's/, $//'); fi
  if [[ -n $added ]]; then
    gh issue comment "$n" --body "Depends on: added $added (flow ticket depends), so flow loop and flow ticket next wait until merged. Not needed? flow ticket depends $n --drop $(printf '%s' "$added" | tr -d '#,')" >/dev/null 2>&1 || true
    echo "#$n: depends on $keep (added $added): flow loop and flow ticket next wait until they are merged"
  else
    gh issue comment "$n" --body "Depends on: dropped $dropped (flow ticket depends --drop)." >/dev/null 2>&1 || true
    echo "#$n: depends on ${keep:-nothing now} (dropped $dropped)"
  fi
  maybe_sync
}

cmd_log() {
  [[ $# -ge 1 ]] || usage
  local n
  n=$(num "$1")
  shift
  if [[ ${1:-} == --file ]]; then
    gh issue comment "$n" --body-file "${2:?--file needs a path}" >/dev/null
  elif [[ $# -gt 0 ]]; then
    gh issue comment "$n" --body "$*" >/dev/null
  else
    gh issue comment "$n" --body-file - >/dev/null
  fi
  echo "#$n: comment added"
}

# Date of the last retro (a "## YYYY-MM-DD" heading in PROCESS.md), or 1970-01-01.
last_retro() {
  local d=""
  if [[ -f $PROCESS ]]; then
    d=$(grep -oE '^## [0-9]{4}-[0-9]{2}-[0-9]{2}' "$PROCESS" | tail -n1 | cut -c4- || true)
  fi
  echo "${d:-1970-01-01}"
}

# The single open issue labelled "process" that collects general workflow feedback.
process_issue() {
  local n
  n=$(gh issue list --state open --label process --limit 20 --json number,labels \
    --jq '[.[] | select([.labels[].name] | index("open-questions") | not)][0].number // empty' 2>/dev/null || true)
  if [[ -z $n ]]; then
    ensure_label process 7057ff "Feedback about the dev process"
    n=$(gh issue create --title "Process feedback" --label process \
      --body "Notes about the workflow (agents, commands, scripts, setup). Collected by /flow:retro.")
    n=${n##*/}
  fi
  [[ $n =~ ^[0-9]+$ ]] || { echo "Could not find or create the 'Process feedback' issue." >&2; exit 1; }
  echo "$n"
}

cmd_retro() {
  local n tmp
  if [[ ${1:-} =~ ^#?[0-9]+$ ]]; then
    n=$(num "$1")
    shift
  else
    n=$(process_issue)
  fi
  tmp=$(mktemp)
  {
    echo "### Retro"
    echo
    if [[ ${1:-} == --file ]]; then cat "${2:?--file needs a path}"
    elif [[ $# -gt 0 ]]; then echo "$*"
    else cat; fi
  } >"$tmp"
  gh issue comment "$n" --body-file "$tmp" >/dev/null
  rm -f "$tmp"
  if [[ ${1:-} == --file ]]; then
    case "$2" in .ticket-drafts/*|"$ROOT"/.ticket-drafts/*) rm -f "$2" ;; esac
  fi
  echo "#$n: retro note added"
}

cmd_metrics() {
  gh issue list --state closed --limit 1000 --json number,title,milestone,labels,comments,closedAt --jq '
    def rank: {"todo": 0, "spec": 1, "ready": 2, "in-progress": 3, "review": 4, "done": 5}[.];
    sort_by(.number)[] | select([.labels[].name] | index("process") | not) |
    [.comments[].body] as $b |
    [$b[] | capture("^status: (?<a>[a-z-]+) -> (?<b>[a-z-]+)")] as $t |
    ([.comments[] | select(.body | test("-> ready$")) | .createdAt] | first) as $ready |
    [ (.number | tostring), (.milestone.title // "-"),
      ([$b[] | select(startswith("### Review ("))] | length | tostring),
      ([$b[] | select(startswith("### Review (VERDICT: CHANGES_REQUESTED"))] | length | tostring),
      ([$t[] | select((.a | rank) != null and (.b | rank) != null and (.b | rank) < (.a | rank))] | length | tostring),
      ([$b[] | select(startswith("Review disagreement:"))] | length | tostring),
      (if $ready and .closedAt then ((((.closedAt | fromdate) - ($ready | fromdate)) / 8640 | floor) / 10 | tostring) else "-" end),
      ([$b[] | select(startswith("### Retro"))] | length | tostring),
      .title
    ] | @tsv' |
    awk -F'\t' '
      NR == 1 { printf "%-5s %-4s %-8s %-8s %-7s %-9s %-6s %-6s %s\n", "#", "MS", "REVIEWS", "CHANGES", "REWORK", "DISAGREE", "DAYS", "RETRO", "TITLE" }
      {
        printf "%-5s %-4s %-8s %-8s %-7s %-9s %-6s %-6s %s\n", "#" $1, $2, $3, $4, $5, $6, $7, $8, $9
        n++; r += $3; c += $4; w += $5; d += $6
        if ($7 != "-") { t += $7; tn++ }
      }
      END {
        if (!n) { print "No closed tickets yet."; exit }
        printf "-- %d closed: avg %.1f reviews, %.1f change requests, %.1f rework steps; %d review disagreements; avg %s days ready->done\n",
          n, r / n, c / n, w / n, d, (tn ? sprintf("%.1f", t / tn) : "-")
      }
    '
}

cmd_retro_notes() {
  local since
  since=$(last_retro)
  if [[ ${1:-} == --since ]]; then since="${2:?--since needs YYYY-MM-DD}"; fi
  [[ $since =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || { echo "Bad date: $since" >&2; exit 1; }
  echo "Retro notes, review disagreements and change requests since $since:"
  gh issue list --state all --limit 1000 --json number,title,comments --jq "
    .[] | .number as \$n | .title as \$t | .comments[] |
    select(.createdAt >= \"$since\") |
    select(.body | startswith(\"### Retro\") or startswith(\"Review disagreement:\")
                   or startswith(\"### Review (VERDICT: CHANGES_REQUESTED\")) |
    \"--- #\(\$n) \(\$t) (@\(.author.login), \(.createdAt[0:10]))\n\(.body[0:1500])\""
}

cmd_retro_due() {
  local since n
  since=$(last_retro)
  n=$(gh issue list --state closed --limit 1000 --json closedAt,labels --jq "
    [.[] | select([.labels[].name] | index(\"process\") | not) | select(.closedAt >= \"$since\")] | length")
  if (( n >= ${RETRO_EVERY:-10} )); then echo "Retro due: $n tickets closed since $since. Run /flow:retro."; fi
}

cmd_ask() {
  [[ $# -ge 2 ]] || usage
  local n k
  n=$(num "$1")
  shift
  k=$(gh issue view "$n" --json comments --jq '[.comments[].body | select(test("^Question Q[0-9]+:"))] | length')
  k=$((k + 1))
  gh issue comment "$n" --body "Question Q$k: $*" >/dev/null
  echo "#$n: asked Q$k (listed in shared-specs/OPEN-QUESTIONS.md until answered)"
  maybe_sync
}

cmd_answer() {
  [[ $# -ge 3 ]] || usage
  local n id k have text open
  n=$(num "$1")
  id=$(printf '%s' "$2" | tr '[:lower:]' '[:upper:]')
  shift 2
  if [[ $id =~ ^[QLD][0-9]+$ ]]; then
    # Only an id the ticket has: an answer to one it does not have yet would settle a later one unseen.
    k=${id:1}
    have=$(gh issue view "$n" --json comments --jq '[.comments[].body | gsub("\r"; "")] as $b | {
      Q: ([$b[] | select(test("^Question Q[0-9]+:"))] | length),
      L: ([$b[] | select(startswith("### Retro")) | split("\n")[] | select(test("^\\s*- Lead:"))] | length),
      D: ([$b[] | select(test("^Decision D[0-9]+:"))] | length) } | .'"${id:0:1}")
    if ((10#$k < 1 || 10#$k > ${have:-0})); then
      echo "#$n has no ${id:0:1}$((10#$k)) (it has ${have:-0}). Check the ticket and the id: flow ticket show $n" >&2
      # A spec's open questions are numbered 1, 2... in its "### Open questions", not Q1, Q2...
      if [[ ${id:0:1} == Q ]]; then
        open=$(spec_state "$n" 2>/dev/null || true)
        open=${open%% *}
        if [[ $open =~ ^[1-9][0-9]*$ ]]; then
          echo "Its spec has $open open question(s), numbered in its \"### Open questions\": answer them with" >&2
          echo "  flow ticket answer $n spec \"$((10#$k))) ...\" (all you answer in one text: \"1) ... 2) ...\")" >&2
        fi
      fi
      exit 1
    fi
  fi
  case "$id" in
    SPEC)
      gh issue comment "$n" --body "Answers to spec questions: $*" >/dev/null
      if [[ $(spec_approval) == auto ]]; then
        echo "#$n: spec answers posted. The next flow loop run has the architect apply them (spec.approval=auto), or run /flow:spec $n again."
      else
        echo "#$n: spec answers posted. Run /flow:spec $n again so the architect applies them."
      fi ;;
    Q[0-9]*|L[0-9]*)
      gh issue comment "$n" --body "Answer $id: $*" >/dev/null
      echo "#$n: answered $id" ;;
    D[0-9]*)
      # One line, as the lists read it, and classified as they classify it.
      text=$(printf '%s' "$*" | tr '\r\n' '  ')
      gh issue comment "$n" --body "Answer $id: $text" >/dev/null
      if confirms "$text"; then
        echo "#$n: $id confirmed"
      else
        echo "#$n: $id changed: later tickets follow your answer (to keep it as it is instead, answer: ok)."
        echo "  The code of #$n still follows the old decision: fix it on its branch if it is not merged yet,"
        echo "  else plan a ticket for the change (/flow:plan)."
        followers "$n"
      fi ;;
    *) echo "Use 'spec', a question id like Q1, a lead point id like L1, or a decision id like D1." >&2; exit 1 ;;
  esac
  maybe_sync
}

# The answers that confirm a decision as it is ("ok", "yes", "looks good", "lgtm, thanks"...); any other
# answer changes it ("ok, but ..." too).
CONFIRM_RE='^[[:space:]]*(ok|okay|yes|yep|yeah|yes please|sure|fine|good|correct|right|agree|agreed|approve|approved|confirm|confirmed|keep|keep it|lgtm|looks good|sounds good|go ahead)[[:space:]]*[.!]*[[:space:]]*(,?[[:space:]]*(thanks|thank you)[[:space:]]*[.!]*[[:space:]]*)?$'
confirms() { [[ $(printf '%s' "$1" | tr '[:upper:]' '[:lower:]') =~ $CONFIRM_RE ]]; }

# followers <N>: tickets that may already follow a decision of #N (those depending on it, all the way up, and
# those of the same feature) and are in progress, in review or done.
followers() {
  local list
  list=$(issues_tsv | awk -F'\t' -v n="$1" '
    { id[NR] = $1; st[$1] = $2; feat[$1] = $3; deps[$1] = $6 }
    END {
      on[n] = 1
      do { grew = 0
        for (i = 1; i <= NR; i++) if (!(id[i] in on)) {
          m = split(deps[id[i]], d, ",")
          for (j = 1; j <= m; j++) if (d[j] in on) { on[id[i]] = 1; grew = 1; break }
        }
      } while (grew)
      for (i = 1; i <= NR; i++) {
        x = id[i]
        if (x != n && ((x in on) || (feat[n] != "" && feat[x] == feat[n])) && st[x] ~ /^(in-progress|review|done)$/)
          out = out (out ? ", " : "") "#" x " (" st[x] ")"
      }
      if (out) print out
    }')
  if [[ -n $list ]]; then
    echo "  Tickets that may follow the old decision too (they depend on #$1 or share its feature): $list."
  fi
}

# Decisions the dev made where the spec left room, that later tickets must follow too: "Decision Dn: ..."
# comments (flow ticket decide), so every branch and session sees them at once, merged or not.
cmd_decide() {
  local researched="" a args=()
  for a in "$@"; do
    if [[ $a == --researched ]]; then researched="[researched] "; else args+=("$a"); fi
  done
  set -- ${args[@]+"${args[@]}"}
  [[ $# -ge 2 ]] || usage
  local n k text
  n=$(num "$1")
  shift
  text="$researched$(printf '%s' "$*" | tr '\r\n' '  ')"
  k=$(gh issue view "$n" --json comments --jq '[.comments[].body | select(test("^Decision D[0-9]+:"))] | length')
  k=$((k + 1))
  gh issue comment "$n" --body "Decision D$k: $text" >/dev/null
  echo "#$n: recorded D$k (later tickets see it in flow ticket context; the lead confirms or changes it)"
  maybe_sync
}

# Every decision, on open and closed tickets, by ticket number: number<TAB>Dn<TAB>proposed|confirmed|changed
# <TAB>text<TAB>the lead's answer<TAB>milestone<TAB>feature<TAB>title<TAB>recorded at<TAB>answered at
decisions_tsv() {
  gh issue list --state all --limit 1000 --json number,title,labels,milestone,comments --jq '
    sort_by(.number)[] | select([.labels[].name] | index("process") | not) |
    .number as $n | .title as $t | (.milestone.title // "") as $m |
    ([.labels[].name | select(startswith("feature:")) | ltrimstr("feature:")] | first // "") as $f |
    [.comments[] | .createdAt as $c | .body | gsub("\r"; "") |
      capture("^Answer (?<id>D[0-9]+): *(?<a>[^\n]*)") | . + {at: $c}] as $ans |
    .comments[] | .createdAt as $c | .body | gsub("\r"; "") |
    capture("^Decision (?<id>D[0-9]+): *(?<d>[^\n]*)") | . as $dec |
    ([$ans[] | select(.id == $dec.id)] | last) as $a |
    [($n | tostring), .id, .d, ($a.a // ""), $m, $f, $t, ($c // ""), ($a.at // "")] | @tsv' |
    awk -F'\t' -v OFS='\t' -v re="$CONFIRM_RE" '
      { st = $4 == "" ? "proposed" : (tolower($4) ~ re ? "confirmed" : "changed"); print $1, $2, st, $3, $4, $5, $6, $7, $8, $9 }'
}

cmd_decisions() {
  [[ $# -eq 0 ]] || usage
  decisions_tsv | awk -F'\t' '
    { n++; printf "#%s %s [%s] %s%s  (%s)\n", $1, $2, $3, $4, ($3 == "changed" ? " -> the lead: " $5 : ""), $8 }
    END { if (!n) print "No decisions yet (flow ticket decide N \"...\" records one)." }'
}

# The big picture for one ticket, read before speccing or coding it so that what the spec leaves open is
# chosen in line with the milestone and with what other tickets built and decided: the milestone's goal and
# the feature (BRIEF.md, and where the design docs name it), the milestone's other tickets, each dependency's
# state and the files it changed, the decisions of tickets (dependencies first), and what changed since the
# spec was approved. Facts only, kept short. --decisions prints only the decisions (for the review input).
cmd_context() {
  local only=0 a args=()
  for a in "$@"; do
    if [[ $a == --decisions ]]; then only=1; else args+=("$a"); fi
  done
  [[ ${#args[@]} -eq 1 ]] || usage
  local n tmp row st feat ms deps title
  n=$(num "${args[0]}")
  tmp=$(mktemp -d)
  trap "rm -rf '$tmp'" EXIT
  # Teammates' ticket branches and the newest default branch (best effort; not needed for the decisions).
  if ((!only)); then fetch_origin; fi
  issues_tsv >"$tmp/issues.tsv"
  row=$(awk -F'\t' -v n="$n" '$1 == n' "$tmp/issues.tsv")
  if [[ -z $row ]]; then echo "#$n: no such ticket." >&2; exit 1; fi
  st=$(cut -f2 <<<"$row"); feat=$(cut -f3 <<<"$row"); ms=$(cut -f4 <<<"$row")
  deps=$(cut -f6 <<<"$row"); title=$(cut -f7 <<<"$row")
  decisions_tsv >"$tmp/decisions.tsv"
  # Its dependencies all the way down: a dependency's own dependencies shaped what it built.
  awk -F'\t' -v n="$n" '
    { d[$1] = $6 }
    END {
      seen[n] = 1; todo[1] = n; k = 1
      while (k > 0) {
        x = todo[k--]; m = split(d[x], a, ",")
        for (i = 1; i <= m; i++) if (!(a[i] in seen)) { seen[a[i]] = 1; todo[++k] = a[i]; print a[i] }
      }
    }' "$tmp/issues.tsv" >"$tmp/alldeps"

  # decisions_section <groups>: 5 = every decision; 4 = only this ticket's, its dependencies', its feature's
  # and its milestone's (the review input: the others do not concern the change), the rest counted.
  decisions_section() {
    echo "## Decisions"
    echo "(follow them where the spec leaves room; a changed one as the lead's answer says)"
    awk -F'\t' -v n="$n" -v feat="$feat" -v ms="$ms" -v max=40 -v groups="$1" '
      FILENAME == ARGV[1] { dep[$1] = 1; next }
      FILENAME == ARGV[2] { st[$1] = $2; next }
      {
        g = $1 == n ? 1 : ($1 in dep) ? 2 : (feat != "" && $7 == feat) ? 3 : (ms != "" && $6 == ms) ? 4 : 5
        lbl = g == 1 ? "this ticket" : g == 2 ? "dependency" : g == 3 ? "same feature" : g == 4 ? "same milestone" : "other"
        # A blocked ticket waits for the lead: its work, and so its decisions, may still change.
        if ($1 != n && st[$1] == "blocked") lbl = lbl ", ticket blocked"
        line[g, ++cnt[g]] = sprintf("- #%s %s [%s, %s]: %s%s", $1, $2, $3, lbl, $4, $3 == "changed" ? " -> the lead: " $5 : "")
      }
      END {
        for (g = 1; g <= 5; g++) for (i = 1; i <= cnt[g]; i++) {
          if (g <= groups && shown < max) { print line[g, i]; shown++ } else if (g <= groups) more++; else others++
        }
        if (!shown) print "None yet."
        if (more) print "(" more " more: flow ticket decisions)"
        if (others) print "(" others " of other features and milestones: flow ticket decisions)"
      }' "$tmp/alldeps" "$tmp/issues.tsv" "$tmp/decisions.tsv"
  }
  if ((only)); then decisions_section 4; return 0; fi

  local base approved saved started written at what note d drow dst dtitle closed ref files nfiles since flags="" docs
  base=$(default_base)
  base=${base:-HEAD}
  # The spec's approval (spec -> ready, or todo -> ready when set by hand); unblocking (blocked -> ready) is not one.
  # Before it, the time the spec was last saved (flow ticket section N Spec stamps it): what changed since is
  # what a rerun of the architect must check. A spec saved before the stamp existed: the time the ticket last
  # went to spec, earlier than the save, so it shows more changes rather than fewer.
  read -r approved saved started written < <(gh issue view "$n" --json comments,body --jq '
    [([.comments[] | select(.body | test("^status: (spec|todo) -> ready"))] | last | .createdAt // "-"),
     ((.body // "") | [capture("<!-- flow: spec saved (?<t>[^ ]+) -->"; "g").t] | last // "-"),
     ([.comments[] | select(.body | test("^status: [a-z-]+ -> spec\\s*$"))] | last | .createdAt // "-"),
     (if (.body // "") | gsub("\r"; "") | split("\n") | any(.[]; test("^#+ *Open questions")) then "y" else "-" end)] | @tsv')
  [[ $approved != - ]] || approved=""
  [[ $saved != - ]] || saved=""
  at=$approved what=approved
  if [[ -z $at && -n $saved ]]; then at=$saved what=written; fi
  note=""
  if [[ -z $at && $started != - && $written == y ]]; then at=$started what=written note=" - no saved time: since it went to spec"; fi
  echo "# Context for #$n $title ($st)"
  echo
  echo "## Milestone ${ms:-(none)}, feature ${feat:-(none)}"
  if [[ -f $BRIEF ]]; then
    if [[ -n $ms ]]; then
      awk -v ms="$ms" '
        /^## Milestones/ { f = 1; next } /^## / { f = 0 }
        f && index($0, "**" ms ":**") {
          gsub(/<!--[^>]*-->/, ""); gsub(/\*\*/, ""); sub(/^[-* \t]+/, ""); sub(/[ \t]+$/, "")
          if ($0 != ms ":") print "Goal of " $0; exit
        }' "$BRIEF"
    fi
    if [[ -n $feat ]]; then
      awk -F'|' -v f="$feat" '
        /^## Features/ { in_f = 1; next } /^## / { in_f = 0 }
        in_f {
          id = $2; gsub(/^ +| +$/, "", id)
          if (id != f) next
          for (i = 3; i <= 6; i++) { gsub(/<!--[^>]*-->/, "", $i); gsub(/^ +| +$/, "", $i) }
          printf "Feature %s: %s (priority %s)%s\n", f, ($3 == "" ? "(no name)" : $3), ($5 == "" ? "-" : $5), ($6 == "" ? "" : "; notes: " $6)
          exit
        }' "$BRIEF"
    fi
    awk '
      /^## Constraints/ { f = 1; next } /^## / { f = 0 }
      f { gsub(/<!--[^>]*-->/, ""); sub(/[ \t]+$/, ""); if ($0 != "" && $0 !~ /:$/ && ++k <= 6) out = out "\n" $0 }
      END { if (out != "") print "Constraints and non-goals (BRIEF.md):" out }' "$BRIEF"
  fi
  if [[ -n $feat ]]; then
    local docfiles=()
    # SCREENS.md first: the list stops after 8 lines, and GDD and ECONOMY name a feature often
    for d in shared-specs/SCREENS.md shared-specs/GDD.md shared-specs/PRODUCT.md shared-specs/ECONOMY.md \
      shared-specs/ARCHITECTURE.md; do
      if [[ -f $d ]]; then docfiles+=("$d"); fi
    done
    : >"$tmp/mentions"
    if ((${#docfiles[@]})); then
      awk -v f="$feat" '
        FNR == 1 { h = "" }
        /^#+ / { h = $0 }
        match($0, "(^|[^A-Za-z0-9])" f "([^A-Za-z0-9]|$)") {
          if (++k > 8) { more++; next }
          print "- " FILENAME ":" FNR (h != "" ? " (" h ")" : "")
        }
        END { if (more) print "  (" more " more: grep -n " f " shared-specs/*.md)" }' "${docfiles[@]}" >"$tmp/mentions"
    fi
    if [[ -s $tmp/mentions ]]; then
      echo "Where the design docs name $feat (read those parts when a choice depends on them):"
      cat "$tmp/mentions"
    fi
  fi

  if [[ -n $ms ]]; then
    echo
    echo "## Tickets of $ms (stay within this ticket: what another one owns is built there)"
    awk -F'\t' -v n="$n" -v ms="$ms" -v deps=",$(paste -sd, - <"$tmp/alldeps")," -v max=30 '
      $1 != n && index("," $6 ",", "," n ",") && $4 != ms { later = later (later ? ", " : "") "#" $1 " " $7 }
      $4 == ms {
        tag = $1 == n ? " <- this ticket" : index(deps, "," $1 ",") ? " (dependency)" : index("," $6 ",", "," n ",") ? " (depends on this one)" : ""
        if (++k <= max) printf "- #%s %s [%s%s]%s\n", $1, $7, $2, ($5 != "" && $2 != "done" ? ", @" $5 : ""), tag
      }
      END {
        if (k > max) printf "(%d more: flow ticket milestone %s)\n", k - max, ms
        if (later) print "Later tickets in other milestones that depend on this one: " later
      }' "$tmp/issues.tsv"
  fi

  echo
  echo "## Dependencies"
  if [[ -z $deps ]]; then echo "None."; fi
  for d in ${deps//,/ }; do
    drow=$(awk -F'\t' -v d="$d" '$1 == d' "$tmp/issues.tsv")
    dst=$(cut -f2 <<<"$drow"); dtitle=$(cut -f7 <<<"$drow")
    files=""
    if [[ $dst == done ]]; then
      closed=$(gh issue view "$d" --json closedAt --jq '.closedAt // ""' 2>/dev/null || true)
      echo "- #$d $dtitle: done (merged${closed:+ ${closed%%T*}})"
      files=$(git log "$base" -F --grep="(#$d)" --name-only --format= 2>/dev/null | sed '/^$/d' | sort -u)
      if [[ -n $at && -n $closed && $closed > $at ]]; then
        flags="$flags- #$d was merged after this spec was $what: check the spec against what it built."$'\n'
      fi
    else
      ref=$(ticket_branch_ref "$d")
      if [[ -z $ref ]]; then
        echo "- #$d $dtitle: ${dst:-unknown}, no branch yet (nothing built: its spec on the issue is all there is)"
      else
        if git merge-base --is-ancestor "$ref" HEAD 2>/dev/null; then
          echo "- #$d $dtitle: ${dst:-unknown}, not merged; this branch has its commits ($ref)"
        else
          echo "- #$d $dtitle: ${dst:-unknown}, not merged; its commits are on $ref only (git diff $base...$ref)"
        fi
        files=$(git diff --name-only "$base...$ref" 2>/dev/null || true)
        if [[ -n $at ]]; then
          since=$(git rev-list --count --no-merges --since="$at" "$base..$ref" 2>/dev/null || echo 0)
          if ((since > 0)); then
            flags="$flags- #$d has $since commit(s) on $ref since this spec was $what: check the spec against them."$'\n'
          fi
        fi
      fi
    fi
    if [[ -n $files ]]; then
      nfiles=$(printf '%s\n' "$files" | wc -l | tr -d ' ')
      echo "  changed $nfiles file(s): $(printf '%s\n' "$files" | awk 'NR <= 12 { out = out (out ? ", " : "") $0 } END { print out (NR > 12 ? ", ..." : "") }')"
    fi
  done
  if [[ -n $deps ]]; then
    echo "Their notes for this ticket (\"Note from #...\") are in flow ticket show $n."
  fi

  echo
  decisions_section 5

  # Questions related tickets wait on: a ticket that needs the same answer refers to it instead of asking again.
  local oq
  oq=$(issue_questions_tsv | awk -F'\t' -v n="$n" -v feat="$feat" -v ms="$ms" '
    FILENAME == ARGV[1] { dep[$1] = 1; next }
    FILENAME == ARGV[2] { f[$1] = $3; m[$1] = $4; next }
    $2 != n && (($2 in dep) || (feat != "" && f[$2] == feat) || (ms != "" && m[$2] == ms)) && k++ < 10 {
      print "- #" $2 " " $3 ($1 == "spec" ? " (spec): " : ": ") $4 }' "$tmp/alldeps" "$tmp/issues.tsv" -) || oq=""
  if [[ -n $oq ]]; then
    echo
    echo "## Open questions of related tickets"
    echo "(not answered yet; if you need the same answer, do not ask it again: refer to the ticket and its id)"
    printf '%s\n' "$oq"
  fi

  echo
  if [[ -z $at ]]; then
    echo "## Since the spec was approved"
    echo "Not approved yet."
  else
    echo "## Since the spec was $what (${at%%T*}$note)"
    # First parents only: a merge counts at its own date, when it brought the docs to the default branch.
    docs=$(git log "$base" --first-parent --since="$at" -n 8 --format='  - %h %cs %s' -- shared-specs \
      ':(exclude)shared-specs/PROCESS.md' ':(exclude)shared-specs/HEALTH.md' ':(exclude)shared-specs/GROWTH.md' 2>/dev/null || true)
    if [[ -n $docs ]]; then flags="$flags- Design docs or data changed on $base:"$'\n'"$docs"$'\n'; fi
    # Decisions of related tickets (dependencies, same feature or milestone) recorded or changed since.
    docs=$(awk -F'\t' -v n="$n" -v feat="$feat" -v ms="$ms" -v since="$at" '
      FILENAME == ARGV[1] { dep[$1] = 1; next }
      $1 != n && (($1 in dep) || (feat != "" && $7 == feat) || (ms != "" && $6 == ms)) &&
        ($9 > since || ($3 == "changed" && $10 > since)) { out = out (out ? ", " : "") "#" $1 " " $2 }
      END { if (out) print out }' "$tmp/alldeps" "$tmp/decisions.tsv")
    if [[ -n $docs ]]; then
      flags="$flags- Decisions recorded or changed since (see Decisions): $docs: check the spec against them."$'\n'
    fi
    if [[ -n $flags ]]; then printf '%s' "$flags"; else echo "Nothing changed that the spec could not know."; fi
  fi
}

# Points for the lead from ticket comments, on open and closed tickets:
#   lead      bullets starting "- Lead:" in "### Retro" comments; the n-th of a ticket is Ln, resolved by an
#             "Answer Ln:" comment
#   decision  "Decision Dn:" comments (flow ticket decide) without an "Answer Dn:" comment
# Output: kind<TAB>number<TAB>title<TAB>Ln: text<TAB>
lead_points_tsv() {
  gh issue list --state all --limit 1000 --json number,title,labels,comments --jq '
    sort_by(.number)[] | select([.labels[].name] | index("process") | not) |
    .number as $n | .title as $t | [.comments[].body | gsub("\r"; "")] as $b |
    [$b[] | capture("^Answer (?<id>[LD][0-9]+):").id] as $answered |
    ([$b[] | select(startswith("### Retro")) | split("\n")[] | select(test("^\\s*- Lead:"))
      | sub("^\\s*- Lead:\\s*"; "")] as $pts |
     range(0; $pts | length) as $i | "L\($i + 1)" as $id |
     select($answered | any(. == $id) | not) |
     ["lead", ($n | tostring), $t, "\($id): \($pts[$i])", ""] | @tsv),
    ($b[] | capture("^Decision (?<id>D[0-9]+): *(?<d>[^\n]*)") |
     select(.id as $i | $answered | any(. == $i) | not) |
     ["decision", ($n | tostring), $t, "\(.id): \(.d)", ""] | @tsv)'
}

# Lowercase words joined by "-", at most 40 characters.
slugify() {
  printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//' |
    cut -c1-40 | sed -E 's/-+$//'
}

# Changed files that are real work: everything git reports, except files whose only changes are the
# ones flow ticket regenerates itself (OPEN-QUESTIONS.md, STATUS.md; in projects not yet upgraded, the old
# Status block of BRIEF.md).
unrelated_changes() {
  local line path qrel="${QUESTIONS#"$ROOT"/}" brel="${BRIEF#"$ROOT"/}" srel="${STATUS_FILE#"$ROOT"/}"
  git status --porcelain --untracked-files=normal | while IFS= read -r line; do
    path="${line:3}"
    case "$path" in
      "$qrel"|"$srel") continue ;;
      "$brel")
        if [[ ${line:0:2} == " M" ]] && diff -q <(git show "HEAD:$path" 2>/dev/null | sed '/STATUS:BEGIN/,/STATUS:END/d') \
             <(sed '/STATUS:BEGIN/,/STATUS:END/d' "$path") >/dev/null; then continue; fi ;;
    esac
    echo "$path"
  done
}

# Best effort: refresh origin's branches, so a teammate's ticket branch and the newest default branch are
# seen. Offline or without access it goes on with the branches as last fetched.
fetch_origin() {
  git remote get-url origin >/dev/null 2>&1 || return 0
  GIT_TERMINAL_PROMPT=0 git fetch -q --no-tags origin 2>/dev/null ||
    echo "(could not fetch origin: using its branches as last fetched)" >&2
}

# A ticket's branch: the local story/N-*, else origin/story/N-* (printed with "origin/"), else nothing.
ticket_branch_ref() {
  local b
  b=$(git branch --list "story/$1-*" --format='%(refname:short)' | head -n1)
  if [[ -z $b ]]; then b=$(git branch -r --list "origin/story/$1-*" --format='%(refname:short)' | head -n1); fi
  printf '%s' "$b"
}

# The default branch new ticket branches start from: origin's copy, or the local one when it already
# contains origin's (local commits not pushed yet). Prints nothing in a repo without main or master.
default_base() {
  local name c loc rem
  name=$(git symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null || true)
  name=${name#origin/}
  if [[ -z $name ]]; then
    for c in main master; do
      if git rev-parse -q --verify "refs/heads/$c" >/dev/null ||
        git rev-parse -q --verify "refs/remotes/origin/$c" >/dev/null; then
        name=$c
        break
      fi
    done
  fi
  [[ -n $name ]] || return 0
  loc=$(git rev-parse -q --verify "refs/heads/$name" || true)
  rem=$(git rev-parse -q --verify "refs/remotes/origin/$name" || true)
  if [[ -z $rem ]]; then
    echo "$name"
  elif [[ -n $loc ]] && git merge-base --is-ancestor "$rem" "$loc"; then
    echo "$name"
  else
    echo "origin/$name"
  fi
}

# Switch to the ticket's branch: an existing local or remote story/N-* branch, or a new story/N-<slug>.
# A new branch starts from the default branch, not from whatever branch is checked out (that would carry
# another ticket's commits into this one), except when exactly one dependency is not merged yet and has a
# branch: then it starts there, so the spec builds on that dependency's contract and data changes.
# Uncommitted work would travel along to the ticket's branch and end up in its commits, so it refuses
# unless --carry says that is intended.
cmd_branch() {
  local carry=0 a args=()
  for a in "$@"; do
    if [[ $a == --carry ]]; then carry=1; else args+=("$a"); fi
  done
  set -- ${args[@]+"${args[@]}"}
  [[ $# -eq 1 ]] || usage
  local n title want existing target dirty base d br deps stacked="" unmerged=""
  n=$(num "$1")
  title=$(gh issue view "$n" --json title --jq .title)
  want="story/$n-$(slugify "$title")"
  existing=$(git branch --list "story/$n-*" --format='%(refname:short)' | head -n1)
  fetch_origin
  base=$(default_base)
  if [[ -n $existing && $(git branch --show-current) == "$existing" ]]; then
    echo "#$n: already on $existing"
    bring_in_default "$n" "$base" || exit $?
    return 0
  fi
  if [[ -z $existing ]]; then
    existing=$(ticket_branch_ref "$n")
    existing=${existing#origin/}
  fi
  target="${existing:-$want}"
  dirty=$(unrelated_changes)
  if [[ -n $dirty && $carry -eq 0 ]]; then
    echo "#$n: not switching to $target: these uncommitted changes would travel along into the ticket:" >&2
    printf '%s\n' "$dirty" | sed 's/^/  /' >&2
    echo "Commit or stash them first (git stash -u), or rerun with --carry if they belong to #$n." >&2
    exit 1
  fi
  # Changes that are only regenerated (OPEN-QUESTIONS.md, BRIEF.md's Status block) are dropped; the next
  # flow ticket command rebuilds them.
  if git ls-files --error-unmatch "$QUESTIONS" >/dev/null 2>&1; then
    git restore --worktree --staged "$QUESTIONS" 2>/dev/null || true
  elif ! git check-ignore -q "$QUESTIONS"; then
    rm -f "$QUESTIONS"
  fi
  if ! printf '%s\n' "$dirty" | grep -qxF "${BRIEF#"$ROOT"/}"; then
    git restore --worktree --staged "$BRIEF" 2>/dev/null || true
  fi
  if [[ -n $existing ]] && git show-ref --verify --quiet "refs/heads/$existing"; then
    git switch -q "$existing" && echo "#$n: switched to $existing"
  elif [[ -n $existing ]]; then
    git switch -q --track "origin/$existing" && echo "#$n: switched to $existing (from origin)"
  else
    deps=$(gh issue view "$n" --json body --jq '(.body // "") | [scan("(?m)^Depends on:[^\n]*")] | first // "" |
      [scan("#([0-9]+)")[]] | join(" ")')
    for d in $deps; do
      [[ $(issue_status "$d" | cut -f1) != done ]] || continue
      br=$(ticket_branch_ref "$d")
      if [[ -n $br ]]; then
        if [[ -z $unmerged ]]; then stacked=$br; else stacked=""; fi
        unmerged="${unmerged:+$unmerged, }#$d"
      fi
    done
    if [[ -n $stacked ]]; then
      git switch -q --no-track -c "$want" "$stacked" &&
        echo "#$n: created $want from $stacked: it depends on $unmerged, which is not merged yet, so it builds on its changes"
    elif [[ -n $base ]]; then
      git switch -q --no-track -c "$want" "$base" && echo "#$n: created $want from $base"
      if [[ -n $unmerged ]]; then
        echo "#$n: its dependencies $unmerged are not merged yet: their branches' changes (contract, data) are not on this branch; read their specs on the issues."
      fi
    else
      git switch -q -c "$want" && echo "#$n: created $want"
    fi
  fi
  bring_in_default "$n" "$base" || exit $?
}

# conflict_parts <file>: where a file in the middle of a merge conflicts: its conflicting parts, under which
# heading for Markdown; or that one side deleted it.
conflict_parts() {
  local f="$1"
  if ! git cat-file -e ":2:$f" 2>/dev/null || ! git cat-file -e ":3:$f" 2>/dev/null; then
    echo "$f (deleted on one side, changed on the other)"
  elif [[ ! -f $f ]] || ! grep -q '^<<<<<<< ' "$f" 2>/dev/null; then
    echo "$f (changed on both sides)"
  else
    awk -v f="$f" -v md="$([[ $f == *.md ]] && echo 1)" '
      md && /^#+ / { h = $0 }
      /^<<<<<<< / { n++; if (md && h != "") { w = w (w == "" ? "" : ", ") "\"" h "\"" } }
      END { printf "%s (%d conflicting part%s%s)\n", f, n, (n == 1 ? "" : "s"), (w != "" ? ": under " w : "") }' "$f"
  fi
}

# doc_merge <file>: a Markdown file under shared-specs/ in the middle of a merge, where in every conflicting part
# both sides only added text (no line of the version they share is changed or removed by both: two specs each
# adding a section at the end of ARCHITECTURE.md). Prints the file with both sides kept, the default branch's
# (merged earlier) first; fails for any other conflict, which stays for the dev (a line both sides changed), and
# when both sides added the same heading at the same place in the outline (both wrote a "## Save format"): kept
# both, the doc would say two things about one subject. Then it says which heading on stderr.
doc_merge() {
  local f="$1" d rc=1 k mk dup
  [[ $f == shared-specs/*.md ]] || return 1
  for k in 1 2 3; do git cat-file -e ":$k:$f" 2>/dev/null || return 1; done
  d=$(mktemp -d)
  # Markers 40 characters long, matched as whole lines: a Markdown line like ======= (a heading's underline) is
  # never taken for one.
  mk=$(printf '%40s' '')
  if git show ":1:$f" >"$d/base" && git show ":2:$f" >"$d/ours" && git show ":3:$f" >"$d/theirs"; then
    git merge-file -p --diff3 --marker-size=40 -L ours -L base -L theirs "$d/ours" "$d/base" "$d/theirs" \
      >"$d/merged" 2>/dev/null || true
    if awk -v lt="${mk// /<} ours" -v bar="${mk// /|} base" -v eq="${mk// /=}" -v gt="${mk// />} theirs" '
      { l = $0; sub(/\r$/, "", l) }
      s == 0 && l == lt { s = 1; o = ""; t = ""; nb = 0; next }
      s == 1 && l == bar { s = 2; next }
      s == 2 && l == eq { s = 3; next }
      s == 3 && l == gt { if (nb) bad = 1; printf "%s%s", t, o; s = 0; n++; next }
      s == 1 { o = o $0 "\n"; next }
      s == 2 { nb++; next }
      s == 3 { t = t $0 "\n"; next }
      { print }
      END { exit (bad || s != 0 || n == 0) }' "$d/merged" >"$d/out"; then
      dup=$(heading_dups "$d/ours" "$d/theirs" "$d/out")
      if [[ -n $dup ]]; then echo "both sides added the heading \"$dup\"" >&2; else cat "$d/out"; rc=0; fi
    fi
  fi
  rm -rf "$d"
  return "$rc"
}

# heading_dups <ours> <theirs> <merged>: a Markdown heading (with the headings above it) that the merged file has
# more often than either side, so both sides added it; prints the first, or nothing. Code blocks are skipped (a
# "# comment" there is no heading).
heading_dups() {
  awk '
    FNR == 1 { fi++; inf = 0; for (i = 1; i <= 6; i++) h[i] = "" }
    { l = $0; sub(/\r$/, "", l); t = l; sub(/^ ? ? ?/, "", t); f3 = substr(t, 1, 3) }
    inf && f3 == fc { inf = 0; next }
    !inf && (f3 == "```" || f3 == "~~~") { inf = 1; fc = f3; next }
    inf { next }
    match(l, /^#+/) && RLENGTH <= 6 && (length(l) == RLENGTH || substr(l, RLENGTH + 1, 1) ~ /[ \t]/) {
      lv = RLENGTH; x = substr(l, lv + 1); sub(/^[ \t]+/, "", x); sub(/[ \t]+$/, "", x)
      h[lv] = x; for (i = lv + 1; i <= 6; i++) h[i] = ""
      p = ""; for (i = 1; i <= lv; i++) p = p "\034" h[i]
      c[fi, p]++
      if (fi == 3) { seen[p] = 1; txt[p] = substr(l, 1, lv) " " x }
    }
    END { for (p in seen) { m = c[1, p]; if (c[2, p] > m) m = c[2, p]; if (c[3, p] > m) { print txt[p]; exit } } }' "$@"
}

# bring_in_default <N> <default branch ref>: merge the default branch into the checked-out ticket branch when it
# lacks commits from it (tickets merged since the branch was made), so the ticket builds on them and its PR does
# not conflict. A conflict only in files the stacks generate (flow stack generated) and in docs where both sides
# only added text (doc_merge) is resolved: the default branch's generated files, generated again from the merged
# sources (flow stack regen), and both sides of the docs. Any other conflict undoes the merge, names the files
# and their conflicting parts, and returns 3: the branch stays as it was. With uncommitted changes nothing is
# merged; it says what to merge. Pushed commits are never rebased.
bring_in_default() {
  local n="$1" base="$2" behind br out conflicted genconf other f gen=() p list tmpd docs=() block="" k=0 e doclist="" msg whys="" w pre
  [[ -n $base ]] || return 0
  behind=$(git rev-list --count "HEAD..$base" 2>/dev/null || echo 0)
  ((behind > 0)) || return 0
  br=$(git branch --show-current)
  # The branch's newer commits on origin (pushed from another checkout) come first: merged onto an old local
  # branch, the default branch would make it diverge from them, and the git pull after would refuse.
  if [[ -z $(git status --porcelain --untracked-files=no) ]] && git rev-parse -q --verify '@{u}' >/dev/null 2>&1 &&
    ! git merge-base --is-ancestor '@{u}' HEAD && git merge-base --is-ancestor HEAD '@{u}' &&
    git merge -q --ff-only '@{u}' >/dev/null 2>&1; then
    echo "#$n: brought in $(git rev-parse --abbrev-ref '@{u}')'s newer commits"
    behind=$(git rev-list --count "HEAD..$base" 2>/dev/null || echo 0)
    ((behind > 0)) || return 0
  fi
  if [[ -n $(git status --porcelain --untracked-files=no) ]]; then
    echo "#$n: $base has $behind commit(s) this branch does not have (merged since it was made). Commit this ticket's changes, then bring them in: git merge $base"
    return 0
  fi
  if out=$(git merge --no-edit "$base" 2>&1); then
    echo "#$n: merged $base into $br ($behind commit(s) merged since the branch was made)"
    return 0
  fi
  if ! git rev-parse -q --verify MERGE_HEAD >/dev/null; then
    echo "#$n: could not merge $base into $br: $(printf '%s\n' "$out" | tail -n 3 | tr '\n' ' ')" >&2
    return 3
  fi
  conflicted=$(git diff --name-only --diff-filter=U)
  while IFS= read -r p; do [[ -n $p ]] && gen+=("$p"); done < <(bash "$SELF/scripts/stack.sh" generated 2>/dev/null)
  genconf=""
  if ((${#gen[@]})); then genconf=$(git diff --name-only --diff-filter=U -- "${gen[@]}"); fi
  other=$conflicted
  if [[ -n $genconf ]]; then other=$(printf '%s\n' "$conflicted" | grep -vxF -f <(printf '%s\n' "$genconf") || true); fi
  tmpd=$(mktemp -d)
  while IFS= read -r f; do
    [[ -n $f ]] || continue
    k=$((k + 1))
    if doc_merge "$f" >"$tmpd/$k" 2>"$tmpd/$k.why"; then
      docs+=("$k" "$f")
    else
      block="$block$f"$'\n'
      if [[ -s $tmpd/$k.why ]]; then whys="$whys$f"$'\t'"$(head -n 1 "$tmpd/$k.why")"$'\n'; fi
    fi
  done <<<"$other"
  list=$(printf '%s\n' "$genconf" | head -n 5 | tr '\n' ' ' | sed 's/ $//')
  (( $(printf '%s\n' "$genconf" | wc -l) <= 5 )) || list="$list..."
  if [[ -z $block ]]; then
    for ((e = 0; e < ${#docs[@]}; e += 2)); do
      f=${docs[e+1]}
      doclist="${doclist:+$doclist, }$(conflict_parts "$f")"
      cp "$tmpd/${docs[e]}" "$f" && git add -- "$f"
    done
    rm -rf "$tmpd"
    if [[ -n $genconf ]]; then
      while IFS= read -r f; do
        if git cat-file -e ":3:$f" 2>/dev/null; then
          git checkout -q --theirs -- "$f" && git add -- "$f"
        else
          git rm -q -f -- "$f"
        fi
      done <<<"$genconf"
      # Untracked files there before the merge (a test's leftovers) stay out of it.
      pre=$(git ls-files --others --exclude-standard -- "${gen[@]}" 2>/dev/null || true)
      # The stacks get the files that conflicted, so each generates only what needs it (a scene build is slow).
      if ! out=$(FLOW_REGEN_FILES="$genconf" bash "$SELF/scripts/stack.sh" regen 2>&1); then
        git merge --abort
        echo "#$n: merging $base into $br conflicted only in generated files ($list)${doclist:+ and in docs where both sides only added text ($doclist)}, but generating them again failed, so the merge was undone and the branch is as it was:" >&2
        printf '%s\n' "$out" | tail -n 5 | sed 's/^/  /' >&2
        echo "Fix that (flow stack regen), then run flow ticket branch $n again." >&2
        return 3
      fi
      # What generating them again changed goes into the merge: every tracked file matched the index before it
      # (the merge starts from a checkout without changes), so a change now is the generator's, also outside
      # the generated paths (a scene build's materials); new files only inside them.
      git add -u
      for p in "${gen[@]}"; do git add -A -- "$p" 2>/dev/null || true; done
      if [[ -n $pre ]]; then
        while IFS= read -r f; do git rm -q --cached -- "$f" 2>/dev/null || true; done <<<"$pre"
      fi
    fi
    git commit -q --no-edit
    msg="#$n: merged $base into $br ($behind commit(s))"
    if [[ -n $doclist ]]; then
      msg="$msg; both sides only added text in $doclist: kept both, $base's first"
      gh issue comment "$n" --body "Merged $base into $br: both sides only added text in $doclist, so both were kept, $base's (merged earlier) first. Check that the order reads well." >/dev/null 2>&1 || true
      if [[ -n $genconf ]]; then msg="$msg; generated files ($list): took $base's and generated them again (flow stack regen)"; fi
    elif [[ -n $genconf ]]; then
      msg="$msg; it conflicted only in generated files ($list): took $base's and generated them again (flow stack regen)"
    fi
    echo "$msg"
    return 0
  fi
  rm -rf "$tmpd"
  echo "#$n: merging $base ($behind commit(s) merged since the branch was made) into $br conflicts:" >&2
  while IFS= read -r f; do
    [[ -n $f ]] || continue
    w=$(printf '%s' "$whys" | awk -F'\t' -v f="$f" '$1 == f { print $2; exit }')
    echo "  $(conflict_parts "$f")${w:+: $w, which would then be in it twice}" >&2
  done <<<"$block"
  for ((e = 0; e < ${#docs[@]}; e += 2)); do
    echo "  $(conflict_parts "${docs[e+1]}"): both sides only added text, keep both" >&2
  done
  if [[ -n $genconf ]]; then echo "  (and generated files, which flow stack regen makes again: $(printf '%s\n' "$genconf" | wc -l | tr -d ' '))" >&2; fi
  git merge --abort
  echo "The merge was undone: the branch is as it was. Resolve it by hand: git merge $base, fix those parts (keep both tickets' changes; generated files: take either side, then flow stack regen), git commit, flow ticket push." >&2
  return 3
}

# Push the current ticket branch. If its pull request was already merged, new commits pushed there would
# never reach main: they move to a fresh branch (<branch>-2, -3...) that gets its own PR.
cmd_push() {
  local br base merged new i
  br=$(git branch --show-current)
  # The remote's own default branch, whatever its name (origin/HEAD is missing in a repo that was not cloned).
  base=$(git ls-remote --symref origin HEAD 2>/dev/null | awk '$1 == "ref:" { sub("^refs/heads/", "", $2); print $2; exit }' || true)
  if [[ -z $br || $br == main || $br == master || $br == "$base" ]]; then
    echo "Not on a ticket branch (current: ${br:-detached HEAD})." >&2
    exit 1
  fi
  merged=$(gh pr list --head "$br" --state merged --json number --jq '.[0].number // empty' 2>/dev/null || true)
  if [[ -n $merged ]]; then
    i=2
    new="$br-$i"
    while git show-ref --verify --quiet "refs/heads/$new" ||
      git ls-remote --exit-code --heads origin "$new" >/dev/null 2>&1; do
      i=$((i + 1))
      new="$br-$i"
    done
    git switch -q -c "$new"
    echo "PR #$merged of $br is already merged, so the new commits go to $new (open a new PR for it)."
    br="$new"
  fi
  git push -q -u origin "$br"
  echo "Pushed $br. PR: gh pr create --fill --head $br"
}

# open_items <file> <heading regex> [answer regex]: unindented numbered items ("1.", "R1.", "H1.") under the
# "## " heading that have no answer below them. Without an answer regex, an answer is any indented line
# under the item (e.g. "   Answer: ..." or just text, a sub-list) except a "Proposed:" default the lead has
# not confirmed; with one, only an indented line matching it counts.
open_items() {
  [[ -f $1 ]] || return 0
  HEAD_RE="$2" ANS_RE="${3:-}" awk '
    function flush() { if (item != "" && !answered) print item; item = ""; answered = 0 }
    { sub(/\r$/, "") }
    # skip <!-- --> comments (templates explain the answer format inside one)
    incomment { if ($0 ~ /-->/) incomment = 0; next }
    /<!--/ { if ($0 !~ /-->/) incomment = 1; next }
    /^## / { flush(); inq = ($0 ~ ENVIRON["HEAD_RE"]); next }
    !inq { next }
    /^[RHG]?[0-9]+[.)][[:space:]]+/ { flush(); item = $0; next }
    /^[^[:space:]]/ { flush(); next }
    item != "" && ENVIRON["ANS_RE"] != "" { if ($0 ~ ENVIRON["ANS_RE"]) answered = 1; next }
    item != "" && /[^[:space:]]/ && !/^[[:space:]]*(\*\*)?[Pp]roposed/ { answered = 1 }
    END { flush() }
  ' "$1"
}

# Questions under "## Open questions" in BRIEF.md with no answer below them.
brief_questions() { open_items "$BRIEF" '^## Open questions'; }

# Suggestions in REFERENCES.md ("R1. [take] ...") without a filled-in "Decision:" line.
reference_suggestions() {
  open_items "$REFERENCES" '^## Suggestions' '^[[:space:]]+([*][*])?Decision:([*][*])?[[:space:]]*[^[:space:]]'
}

# Suggestions in GROWTH.md ("G1. [income] ...") without a filled-in "Decision:" line.
growth_suggestions() {
  open_items "$GROWTH" '^## Suggestions' '^[[:space:]]+([*][*])?Decision:([*][*])?[[:space:]]*[^[:space:]]'
}

# Assets in ASSETS.md (an extension's list) that are made and wait for the lead's review, as `flow asset pending` lists
# them. Read here from the file: this list is also written by the SessionStart hook, which does not see the
# extension plugins, and it must come out the same.
asset_reviews() {
  [[ -f $1 ]] || return 0
  awk '
    function flush() {
      if (id != "" && v["Status"] == "generated")
        print id " " name ": " v["File"] (v["Render"] != "" ? " (review image: " v["Render"] ")" : " (thumbnail: " (v["Thumbnail"] != "" ? v["Thumbnail"] : "none") ")")
      id = ""; split("", v)
    }
    { sub(/\r$/, "") }
    /^## / { flush() }
    /^## A[0-9]+[[:space:]]/ { id = $2; name = $0; sub(/^## A[0-9]+[[:space:]]+/, "", name); next }
    id != "" && match($0, /^- (Status|File|Render|Thumbnail):/) {
      k = substr($0, 3, RLENGTH - 3)
      if (!(k in v)) { x = substr($0, RLENGTH + 1); sub(/^[[:space:]]+/, "", x); v[k] = x }
    }
    END { flush() }' "$1"
}

# Findings in HEALTH.md ("H1. [act] ...") without a filled-in "Decision:" line.
health_findings() {
  open_items "$HEALTH" '^## Findings' '^[[:space:]]+([*][*])?Decision:([*][*])?[[:space:]]*[^[:space:]]'
}

# kind<TAB>number<TAB>title<TAB>question<TAB>flag for open issues:
#   spec  items under "### Open questions" in the issue body (flag y = answers posted since the spec was saved,
#         not applied yet)
#   ask   "Question Qn:" comments without a matching "Answer Qn:" comment
issue_questions_tsv() {
  gh issue list --state open --limit 1000 --json number,title,labels,body,comments --jq "$SPEC_JQ"'
    sort_by(.number)[] | select([.labels[].name] | index("process") | not) |
    .number as $n | .title as $t | [.comments[].body] as $b |
    [$b[] | capture("^Answer (?<id>Q[0-9]+):").id] as $answered |
    answers_pending as $posted |
    (((.body // "") | specq)[] | ["spec", ($n | tostring), $t, ., (if $posted then "y" else "" end)] | @tsv),
    ($b[] | capture("^Question (?<id>Q[0-9]+): (?<q>[\\s\\S]*)")
      | select(.id as $i | $answered | any(. == $i) | not)
      | ["ask", ($n | tostring), $t, "\(.id): \(.q | gsub("\\s+"; " ") | sub(" $"; ""))", ""] | @tsv)'
}

# The default branch as last fetched (origin/HEAD, origin/main or origin/master), for the shared list.
default_ref() {
  local r
  for r in origin/HEAD origin/main origin/master; do
    git rev-parse -q --verify "$r^{commit}" >/dev/null 2>&1 && { echo "$r"; return 0; }
  done
  return 1
}

# collect_questions <dir> <local|shared>: question lists into <dir>. The shared list reads the files
# (BRIEF, REFERENCES, HEALTH, ASSETS) from the default branch, so a teammate on an old branch never
# publishes stale answers; the local list reads the working copy.
collect_questions() {
  local d="$1" mode="$2" ref f
  if [[ $mode == shared ]] && ref=$(default_ref); then
    for f in BRIEF REFERENCES HEALTH ASSETS GROWTH; do
      git show "$ref:shared-specs/$f.md" >"$d/$f.md" 2>/dev/null || rm -f "$d/$f.md"
    done
    (
      BRIEF="$d/BRIEF.md" REFERENCES="$d/REFERENCES.md" HEALTH="$d/HEALTH.md" GROWTH="$d/GROWTH.md"
      brief_questions >"$d/brief"
      reference_suggestions >"$d/refs"
      health_findings >"$d/health"
      growth_suggestions >"$d/growth"
      if [[ -f $REFERENCES ]]; then touch "$d/refs_present"; fi
      if [[ -f $HEALTH ]]; then touch "$d/health_present"; fi
      if [[ -f $GROWTH ]]; then touch "$d/growth_present"; fi
    )
    asset_reviews "$d/ASSETS.md" >"$d/assets"
  else
    brief_questions >"$d/brief"
    reference_suggestions >"$d/refs"
    health_findings >"$d/health"
    growth_suggestions >"$d/growth"
    if [[ -f $REFERENCES ]]; then touch "$d/refs_present"; fi
    if [[ -f $HEALTH ]]; then touch "$d/health_present"; fi
    if [[ -f $GROWTH ]]; then touch "$d/growth_present"; fi
    asset_reviews "$ROOT/shared-specs/ASSETS.md" >"$d/assets"
  fi
}

decisions_open() { awk -F'\t' '$1 == "decision"' "$1/issues" | wc -l | tr -d ' '; }

questions_total() {
  local d="$1"
  echo $(( $(wc -l <"$d/brief") + $(wc -l <"$d/refs") + $(wc -l <"$d/health") + $(wc -l <"$d/growth") + $(wc -l <"$d/assets") + $(awk -F'\t' '$1 == "spec" || $1 == "ask" || $1 == "lead"' "$d/issues" | wc -l) ))
}

# render_questions <dir> <local|shared>: the Markdown list
render_questions() {
  local d="$1" mode="$2"
  {
    if [[ $mode == shared ]]; then
      echo "<!-- flow:open-questions -->"
      echo "# Open questions"
      echo
      echo "_Rewritten by \`flow ticket\` on every change, from the open issues and from BRIEF.md, REFERENCES.md,"
      echo "HEALTH.md and ASSETS.md on the default branch. Do not edit: answer each question where its section says._"
    else
      echo "# Open questions"
      echo
      echo "_Generated by \`flow ticket questions\` from BRIEF.md, REFERENCES.md, HEALTH.md and the open GitHub issues;"
      echo "local only (not in git), do not edit. The shared list is the pinned GitHub issue \"Open questions\"."
      echo "Answer each question where its section says; it disappears on the next ticket change or \`/flow:board\`._"
    fi
    echo
    echo "**$(questions_total "$d") open.** **$(decisions_open "$d") decision(s) to confirm.**"
    echo
    echo "## Brief"
    echo "Answer in \`shared-specs/BRIEF.md\` under \"## Open questions\": write the answer on indented lines below"
    echo "the question, then run \`/flow:kickoff\` again."
    echo
    if [[ -s $d/brief ]]; then sed 's/^/- /' "$d/brief"; else echo "None."; fi
    echo
    if [[ -e $d/refs_present ]]; then
      echo "## Reference suggestions"
      echo "Decide in \`shared-specs/REFERENCES.md\`: take, change (how) or skip (why) on the indented \`Decision:\` line,"
      echo "or tell \`/flow:research R1 take, R2 skip: ...\`. Then \`/flow:refresh\` applies the taken ones."
      echo
      if [[ -s $d/refs ]]; then sed 's/^/- /' "$d/refs"; else echo "None."; fi
      echo
    fi
    if [[ -s $d/assets ]]; then
      echo "## Assets to review"
      echo "Look at each thumbnail, then \`flow asset approve <id>\` or \`flow asset reject <id> \"<what to change>\"\`"
      echo
      sed 's/^/- /' "$d/assets"
      echo
    fi
    if [[ -e $d/growth_present ]]; then
      echo "## Growth suggestions"
      echo "Decide in \`shared-specs/GROWTH.md\`: take (how), later or skip (why) on the indented \`Decision:\` line."
      echo
      if [[ -s $d/growth ]]; then sed 's/^/- /' "$d/growth"; else echo "None."; fi
      echo
    fi
    if [[ -e $d/health_present ]]; then
      echo "## Health findings"
      echo "Decide in \`shared-specs/HEALTH.md\`: do (how), later or skip (why) on the indented \`Decision:\` line,"
      echo "or in \`/flow:health\`."
      echo
      if [[ -s $d/health ]]; then sed 's/^/- /' "$d/health"; else echo "None."; fi
      echo
    fi
    echo "## Specs"
    echo "Answer with \`/flow:answer N spec 1) ... 2) ...\`, then run \`/flow:spec N\` again."
    echo
    awk -F'\t' '$1 == "spec" { printf "- #%s %s: %s%s\n", $2, $3, $4, ($5 == "y" ? " _(answers posted: run /flow:spec " $2 " again)_" : ""); n++ }
                END { if (!n) print "None." }' "$d/issues"
    echo
    echo "## Implementation"
    echo "Answer with \`/flow:answer N Q1 ...\`."
    echo
    awk -F'\t' '$1 == "ask" { printf "- #%s %s: %s\n", $2, $3, $4; n++ } END { if (!n) print "None." }' "$d/issues"
    echo
    echo "## Points for the lead (from retro notes)"
    echo "Decide, then record it with \`/flow:answer N L1 ...\` (or turn it into a ticket with /flow:plan)."
    echo
    awk -F'\t' '$1 == "lead" { printf "- #%s %s: %s\n", $2, $3, $4; n++ } END { if (!n) print "None." }' "$d/issues"
    echo
    echo "## Decisions to confirm (made while implementing, where the spec left room)"
    echo "Later tickets already follow them. Confirm with \`/flow:answer N D1 ok\`, or change one with"
    echo "\`/flow:answer N D1 <what instead>\` (the ticket's code then needs a fix or a new ticket)."
    echo
    awk -F'\t' '$1 == "decision" { printf "- #%s %s: %s\n", $2, $3, $4; n++ } END { if (!n) print "None." }' "$d/issues"
  }
}

# publish_questions <file>: the shared list as one pinned issue ("Open questions", labels process and
# open-questions), rewritten only when it changed (editing an issue body sends no notifications).
# Never fails a ticket command: no repo, no permission or questions.issue=false just skip it.
publish_questions() {
  local body="$1" n current
  [[ ${FLOW_QUESTIONS_ISSUE:-} == false ]] && return 0
  [[ $(sed -n 's/^questions\.issue=//p' "$ROOT/.flow/config" 2>/dev/null | tr -d '\r' | tail -n1) == false ]] && return 0
  n=$(gh issue list --state open --label open-questions --limit 1 --json number --jq '.[0].number // empty' 2>/dev/null) || return 0
  if [[ -z $n ]]; then
    ensure_label process 7057ff "Feedback about the dev process" 2>/dev/null || return 0
    ensure_label open-questions d93f0b "Open questions for the lead, rewritten by flow ticket" 2>/dev/null || return 0
    n=$(gh issue create --title "Open questions" --label process --label open-questions --body-file "$body" 2>/dev/null) || return 0
    n=${n##*/}
    gh issue pin "$n" >/dev/null 2>&1 || true
    return 0
  fi
  current=$(gh issue view "$n" --json body --jq .body 2>/dev/null) || return 0
  if [[ $(printf '%s' "$current" | tr -d '\r') != "$(tr -d '\r' <"$body")" ]]; then
    gh issue edit "$n" --body-file "$body" >/dev/null 2>&1 || true
  fi
}

cmd_questions() {
  local quiet="${1:-}" tmp
  tmp=$(mktemp -d)
  mkdir -p "$tmp/local" "$tmp/shared"
  issue_questions_tsv >"$tmp/issues"
  lead_points_tsv >>"$tmp/issues"
  cp "$tmp/issues" "$tmp/local/issues"
  cp "$tmp/issues" "$tmp/shared/issues"
  collect_questions "$tmp/local" local
  render_questions "$tmp/local" local >"$tmp/local.md"
  cp "$tmp/local.md" "$QUESTIONS"
  collect_questions "$tmp/shared" shared
  render_questions "$tmp/shared" shared >"$tmp/shared.md"
  publish_questions "$tmp/shared.md"
  if [[ $quiet != --quiet ]]; then
    echo "$(questions_total "$tmp/local") open question(s), $(decisions_open "$tmp/local") decision(s) to confirm: shared-specs/OPEN-QUESTIONS.md (shared: the pinned issue \"Open questions\")"
  fi
  rm -rf "$tmp"
}

# Writes shared-specs/STATUS.md from BRIEF.md's Features table and the issues, then OPEN-QUESTIONS.md.
# Both are local files (gitignored): GitHub Issues is the shared record, so branches never conflict here.
cmd_sync() {
  [[ -f $BRIEF ]] || return 0
  local tmp url
  tmp=$(mktemp -d)
  features_tsv >"$tmp/features.tsv"
  issues_tsv >"$tmp/issues.tsv"
  next_lines <"$tmp/issues.tsv" >"$tmp/next.tsv"
  url=$(gh repo view --json url --jq .url 2>/dev/null || true)

  awk -F'\t' -v today="$(date +%F)" -v url="$url" '
    FILENAME == ARGV[1] {
      nf++; fid[nf] = $1; fname[$1] = $2; fms[$1] = $3
      if (!($3 in seen)) { seen[$3] = 1; nm++; ms[nm] = $3 }
      next
    }
    FILENAME == ARGV[2] { nxt[$1] = $2; next }
    {
      total++
      if ($2 == "done") done_n++
      who = $5 ? ", @" $5 : ""
      if ($2 == "in-progress" || $2 == "review") active = active "\n- #" $1 " " $7 " [" $2 who "]"
      if ($2 == "ready") ready = ready "\n- #" $1 " " $7 (who ? " [" substr(who, 3) "]" : "")
      if ($2 == "blocked") blocked = blocked "\n- #" $1 " " $7 who
      if ($3 in fname) {
        ft[$3]++; mt[fms[$3]]++
        if ($2 == "done") { fd[$3]++; md[fms[$3]]++ }
        if ($2 == "blocked") fb[$3]++
        if ($2 == "in-progress" || $2 == "review" || $2 == "done") fs[$3]++
      } else {
        loose = loose (loose ? ", " : "") "#" $1
      }
    }
    function pct(a, b) { return b ? int(100 * a / b) "%" : "-" }
    END {
      printf "_Updated %s from GitHub Issues: %d/%d tickets done (%s)_", today, done_n, total, pct(done_n, total)
      if (url) printf " · [issues](%s/issues) · [milestones](%s/milestones)", url, url
      print "\n"
      print "| Milestone | Done | Tickets | Progress |"
      print "|---|---|---|---|"
      for (i = 1; i <= nm; i++) printf "| %s | %d | %d | %s |\n", ms[i], md[ms[i]], mt[ms[i]], pct(md[ms[i]], mt[ms[i]])
      print ""
      print "| ID | Feature | Milestone | Done | Tickets | State |"
      print "|---|---|---|---|---|---|"
      for (i = 1; i <= nf; i++) {
        f = fid[i]
        if (!ft[f]) st = (fms[f] == "M0" ? "shipped" : "not planned")
        else if (fd[f] == ft[f]) st = "done"
        else if (fb[f]) st = "blocked"
        else if (fs[f]) st = "in progress"
        else st = "planned"
        printf "| %s | %s | %s | %d | %d | %s |\n", f, fname[f], fms[f], fd[f], ft[f], st
      }
      printf "\n**In progress:**%s\n", active ? active : " none"
      if (ready) printf "\n**Spec approved, ready to implement:**%s\n", ready
      if (blocked) printf "\n**Blocked:**%s\n", blocked
      printf "\n**Next to implement:** %s  \n**Next to spec:** %s\n", nxt["implement"], nxt["spec"]
      if (loose) printf "\n**Tickets without a feature:** %s\n", loose
    }
  ' "$tmp/features.tsv" "$tmp/next.tsv" "$tmp/issues.tsv" >"$tmp/block.md"

  {
    echo "# Status"
    echo
    echo "_Generated by \`flow ticket\` from GitHub Issues and the Features table in BRIEF.md; local only (not in git),"
    echo "do not edit. \`/flow:board\` refreshes it._"
    echo
    cat "$tmp/block.md"
  } >"$STATUS_FILE"
  rm -rf "$tmp"
  cmd_questions --quiet
}

# The options each command takes. Any other option-like argument (-x, --word) is refused rather than
# ignored or taken as a title, note or ticket number.
opts_of() {
  case "$1" in
    new) echo "--feature -f --body-file" ;;
    list|ls|next) echo "--milestone -m" ;;
    loop-next) echo "--milestone -m --answered --skip --only" ;;
    show) echo "--all" ;;
    claim) echo "--force" ;;
    section) echo "--file --out" ;;
    log|retro) echo "--file" ;;
    retro-notes) echo "--since" ;;
    branch) echo "--carry" ;;
    context) echo "--decisions" ;;
    decide) echo "--researched" ;;
    depends) echo "--drop" ;;
    questions) echo "--tsv" ;;
  esac
}
check_opts() { # check_opts <command> [args]
  local cmd="$1" known a skip=0
  shift
  known=" $(opts_of "$cmd") "
  for a in "$@"; do
    if ((skip)); then skip=0; continue; fi
    case "$a" in --feature|-f|--body-file|--file|--out|--since|--milestone|-m|--skip|--only) if [[ $known == *" $a "* ]]; then skip=1; continue; fi ;; esac
    if [[ $a =~ ^--?[A-Za-z][A-Za-z0-9-]*(=.*)?$ && $known != *" $a "* ]]; then
      echo "flow ticket $cmd: unknown option '$a'" >&2
      usage
    fi
  done
}

cmd="${1:-}"
shift || true
check_opts "$cmd" "$@"
case "$cmd" in
  init) cmd_init ;;
  new) cmd_new "$@" ;;
  list|ls) cmd_list "$@" ;;
  who) cmd_who ;;
  next) cmd_next "$@" ;;
  loop-next) cmd_loop_next "$@" ;;
  milestone|ms) cmd_milestone "$@" ;;
  show) cmd_show "$@" ;;
  approve) cmd_approve "$@" ;;
  spec-done) cmd_spec_done "$@" ;;
  claim) cmd_claim "$@" ;;
  set) cmd_set "$@" ;;
  section) cmd_section "$@" ;;
  log) cmd_log "$@" ;;
  depends) cmd_depends "$@" ;;
  sync)
    cmd_sync
    echo "Updated shared-specs/STATUS.md and OPEN-QUESTIONS.md"
    if grep -q '<!-- STATUS:BEGIN' "$BRIEF" 2>/dev/null; then
      echo "BRIEF.md still has the old generated Status block: the lead runs \`flow upgrade\` once on main." >&2
    fi ;;
  ask) cmd_ask "$@" ;;
  answer) cmd_answer "$@" ;;
  decide) cmd_decide "$@" ;;
  decisions) cmd_decisions "$@" ;;
  context) cmd_context "$@" ;;
  branch) cmd_branch "$@" ;;
  push) cmd_push ;;
  questions)
    if [[ ${1:-} == --tsv ]]; then issue_questions_tsv; lead_points_tsv; else [[ $# -eq 0 ]] || usage; cmd_questions; fi ;;
  retro) cmd_retro "$@" ;;
  metrics) cmd_metrics ;;
  retro-notes) cmd_retro_notes "$@" ;;
  retro-due) cmd_retro_due ;;
  *) usage ;;
esac
