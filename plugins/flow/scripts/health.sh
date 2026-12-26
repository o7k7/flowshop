#!/usr/bin/env bash
# Whole-project health check support (flow health). /flow:health runs `prepare`, then the flow:auditor
# subagent reads its output, the docs and the code, and writes shared-specs/HEALTH.md.
#   flow health prepare   collect facts into .ticket-drafts/health-input.md: status, open questions,
#                         tickets that need attention, changes since the last check, doc freshness, code markers
#   flow health due       prints a reminder when a check is due: HEALTH_EVERY_DAYS (7) days since the last one
#                         and tickets closed since, or never checked and 3 or more tickets closed
set -uo pipefail

SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT="${FLOW_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
cd "$ROOT"
HEALTH="shared-specs/HEALTH.md"
OUT=".ticket-drafts/health-input.md"
STALE_DAYS="${STALE_DAYS:-4}"

usage() {
  sed -n '3,8p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//' >&2
  exit 1
}

last_check() { sed -n 's/^Checked: \([0-9-]\{10\}\).*/\1/p' "$HEALTH" 2>/dev/null | head -n1; }
epoch() { date -d "$1" +%s 2>/dev/null || date -j -f %F "$1" +%s 2>/dev/null; }
days_since() { echo $(( ($(date +%s) - $(epoch "$1")) / 86400 )); }

# closed_since <YYYY-MM-DD or empty>: "#N title (closed YYYY-MM-DD)" per ticket closed since then
closed_since() {
  gh issue list --state closed --limit 1000 --json number,title,closedAt,labels --jq \
    '.[] | select([.labels[].name] | index("process") | not) | select(.closedAt >= "'"${1:-0000}"'")
     | "#\(.number) \(.title) (closed \(.closedAt[:10]))"' 2>/dev/null
}

cmd_due() {
  local last n
  last=$(last_check)
  n=$(closed_since "$last" | grep -c . || true)
  if [[ -z $last ]]; then
    if (( n >= 3 )); then echo "Health check: never run and $n tickets are closed. The lead runs /flow:health."; fi
  elif (( $(days_since "$last") >= ${HEALTH_EVERY_DAYS:-7} && n > 0 )); then
    echo "Health check due: last one $last, $n ticket(s) closed since. The lead runs /flow:health."
  fi
}

cmd_prepare() {
  local last since rules
  last=$(last_check)
  since="${last:-$(git log --reverse --format=%cs 2>/dev/null | head -n1)}"
  mkdir -p .ticket-drafts
  bash "$SELF/scripts/ticket.sh" sync >/dev/null 2>&1 || true
  {
    echo "# Health check input"
    echo
    echo "Generated $(date +%F). Last check: ${last:-never}. Window: since ${since:-the start}."
    echo
    echo "## Project"
    grep -v '^#' .flow/config 2>/dev/null | sed '/^$/d; s/^/- /'
    echo
    echo "## Status (shared-specs/STATUS.md)"
    if [[ -s shared-specs/STATUS.md ]]; then sed -n '/^_Updated/,$p' shared-specs/STATUS.md
    else echo "(no status: BRIEF.md or GitHub missing)"; fi
    echo
    echo "## Tickets that need attention"
    echo "In progress or in review without an update for $STALE_DAYS+ days, ready and unclaimed for 7+ days,"
    echo "waiting in spec for 5+ days, blocked."
    echo
    gh issue list --state open --limit 1000 --json number,title,labels,assignees,updatedAt --jq '
      .[] | ([.labels[].name | select(startswith("status:")) | sub("status:"; "")][0] // "todo") as $st |
      (((now - (.updatedAt | fromdateiso8601)) / 86400) | floor) as $age |
      (if (.assignees | length) > 0 then ", @" + .assignees[0].login else "" end) as $who |
      select(((($st == "in-progress") or ($st == "review")) and $age >= '"$STALE_DAYS"')
             or ($st == "ready" and $age >= 7) or ($st == "spec" and $age >= 5) or $st == "blocked") |
      "- #\(.number) \(.title) [\($st)\($who)]: no update for \($age) days"' 2>/dev/null | grep . || echo "None."
    echo
    echo "## Open questions (shared-specs/OPEN-QUESTIONS.md)"
    sed -n '/^\*\*[0-9]* open/,$p' shared-specs/OPEN-QUESTIONS.md 2>/dev/null | sed 's/^## /### /'
    echo
    echo "## Since the last check"
    echo "Closed tickets:"
    closed_since "$since" | sed 's/^/- /' | grep . || echo "- none"
    echo
    echo "Commits: $(git rev-list --count --since="$since" HEAD 2>/dev/null || echo 0) on $(git branch --show-current 2>/dev/null)."
    echo "Most changed files:"
    git log --since="$since" --format= --name-only 2>/dev/null | sed '/^$/d' | sort | uniq -c | sort -rn | head -n 15 |
      awk '{ printf "- %s (%d commits)\n", $2, $1 }'
    echo
    echo "## Docs and data: last change"
    for f in shared-specs/*.md shared-specs/data/* shared-specs/proto/*; do
      [[ -f $f ]] || continue
      case "$f" in shared-specs/OPEN-QUESTIONS.md|shared-specs/STATUS.md|"$HEALTH") continue ;; esac
      echo "- $f: $(git log -1 --format=%cs -- "$f" 2>/dev/null || echo uncommitted)"
    done
    echo "- last code change (outside shared-specs/): $(git log -1 --format=%cs -- . ':(exclude)shared-specs' 2>/dev/null)"
    echo
    echo "## TODO / FIXME / HACK markers in code (top files)"
    git grep -c -E 'TODO|FIXME|HACK|XXX' -- . ':(exclude)shared-specs' ':(exclude)*.md' 2>/dev/null |
      sort -t: -k2 -rn | head -n 15 | sed 's/^/- /' | grep . || echo "None."
    echo
    echo "## Reference decisions (shared-specs/REFERENCES.md)"
    awk '/^R[0-9]+[.)]/ { item = $0; next }
         item != "" && /^[[:space:]]+([*][*])?Decision:([*][*])?[[:space:]]*(take|change)/ {
           sub(/^[[:space:]]+/, ""); print "- " item " -> " $0; item = "" }' shared-specs/REFERENCES.md 2>/dev/null |
      grep . || echo "None taken yet."
    echo
    echo "## Stack rules (layout, data, review checklist)"
    rules=$(bash "$SELF/scripts/stack.sh" rules 2>/dev/null)
    if [[ -n $rules ]]; then printf '%s\n' "$rules" | sed 's/^\(#\{1,\}\) /\1## /'; else echo "(no stack rules)"; fi
  } >"$OUT"
  echo "Wrote $OUT ($(wc -l <"$OUT") lines). Last check: ${last:-never}."
}

cmd="${1:-}"
shift || true
case "$cmd" in
  prepare) cmd_prepare ;;
  due) cmd_due ;;
  *) usage ;;
esac
