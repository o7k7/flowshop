#!/usr/bin/env bash
# Review of one ticket's change by the Claude `reviewer` subagent (fresh context, read-only):
#   flow review prepare N [--full]
#                           writes .ticket-drafts/N-review-input.md (stack and project rules, ticket,
#                           changed contract files, diff). After a review that asked for changes, the next
#                           one is a recheck: the previous findings (in the ticket) and only the changes made
#                           since then, for a cheaper model (model.recheck=, default sonnet). --full reviews
#                           the whole change again. A commit in between also makes it a full review.
#                           A small change (review.small_lines=, default 150 changed lines) without .proto or
#                           .sql files is reviewed by a lighter model (model.small_review=, default sonnet).
#   (the reviewer subagent then writes .ticket-drafts/N-review.md)
#   flow review post N      posts the review on issue N; exit 0 on PASS, 2 otherwise
# Which paths count as reviewable code, and the stacks' rules and review checklists, come from the
# stack plugins (flow stack review-paths / flow stack rules).
set -euo pipefail

# The project is the git repository Claude (or you) works in.
ROOT="${FLOW_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

MODE="${1:-}"
shift || true
N="" FULL=0
review_usage() { echo "Usage: flow review prepare <issue number> [--full] | flow review post <issue number>"; }
case "$MODE" in -h|--help) review_usage; exit 0 ;; esac
for a in "$@"; do
  case "$a" in
    --full) [[ $MODE == prepare ]] || { review_usage >&2; exit 1; }; FULL=1 ;;
    -h|--help) review_usage; exit 0 ;;
    *) [[ -z $N && $a =~ ^#?[0-9]+$ ]] || { echo "Unexpected argument: $a" >&2; review_usage >&2; exit 1; }
       N="${a//[^0-9]/}" ;;
  esac
done
[[ ($MODE == prepare || $MODE == post) && -n $N ]] || { review_usage >&2; exit 1; }
mkdir -p .ticket-drafts
IN=".ticket-drafts/$N-review-input.md"
OUT=".ticket-drafts/$N-review.md"
# What was reviewed, as "<HEAD> <tree of the working state>": PENDING is written by prepare; post keeps it as
# LAST when the review asks for changes (the next prepare then rechecks only what changed since).
PENDING=".ticket-drafts/$N-review-pending"
LAST=".ticket-drafts/$N-review-last"

if [[ $MODE == prepare ]]; then
  # One git pathspec per line from the stack plugins; without any, the whole repo minus generated noise.
  PATHS=()
  while IFS= read -r p; do
    if [[ -n $p ]]; then PATHS+=("$p"); fi
  done < <(bash "$SELF/scripts/stack.sh" review-paths 2>/dev/null | tr -d '\r' | awk '!seen[$0]++')
  if (( ${#PATHS[@]} == 0 )); then
    PATHS=(. ':(exclude).ticket-drafts' ':(exclude)*.lock' ':(exclude)*.min.js' ':(exclude)*.svg' ':(exclude)*.png')
  fi
  TMP="$(mktemp -d)"
  trap 'rm -rf "$TMP"' EXIT

  # What the ticket changed: everything since its branch left the default branch (or the branch of an unmerged
  # dependency it was started from), committed or not. Work the ticket already committed (a loop run's WIP
  # commit, a commit after a review) is reviewed too; commits merged in from the default branch are not. On the
  # default branch itself that is the uncommitted changes. Before the first commit: everything.
  review_base() {
    local r refs=() mb best="" d deps
    r=$(git symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null || true)
    refs=(${r:+"$r"} origin/main origin/master main master)
    deps=$(gh issue view "$N" --json body --jq '(.body // "") | [scan("(?m)^Depends on:[^\n]*")] | first // "" |
      [scan("#([0-9]+)")[]] | join(" ")' 2>/dev/null || true)
    for d in $deps; do
      while IFS= read -r r; do [[ -n $r ]] && refs+=("$r"); done < <(git for-each-ref --format='%(refname:short)' \
        "refs/heads/story/$d-*" "refs/remotes/origin/story/$d-*")
    done
    for r in "${refs[@]}"; do
      git rev-parse -q --verify "$r^{commit}" >/dev/null || continue
      mb=$(git merge-base HEAD "$r" 2>/dev/null) || continue
      # The newest such point: the default branch merged in later, or a dependency's branch built on.
      if [[ -z $best ]] || git merge-base --is-ancestor "$best" "$mb"; then best=$mb; fi
    done
    echo "${best:-HEAD}"
  }
  if git rev-parse -q --verify HEAD >/dev/null; then
    BASE=$(review_base)
  else
    BASE="$(git hash-object -t tree /dev/null)"
  fi
  head_now=$(git rev-parse -q --verify HEAD || echo none)

  # The working state (tracked and untracked files, .gitignore respected) as a tree, through a temporary
  # index: the real index and the working tree are not touched.
  snapshot() {
    local real
    real=$(git rev-parse --git-path index)
    if [[ -f $real ]]; then cp "$real" "$TMP/index"; fi
    GIT_INDEX_FILE="$TMP/index" git add -A -- . >/dev/null 2>&1 &&
      GIT_INDEX_FILE="$TMP/index" git write-tree
  }
  tree_now=$(snapshot 2>/dev/null) || tree_now=""

  # A recheck needs the previous review's snapshot, the same HEAD (no commit in between) and no --full.
  recheck=0 why="" last_head="" last_tree=""
  if [[ -s $LAST ]]; then
    read -r last_head last_tree <"$LAST" || true
    if (( FULL )); then why="--full"
    elif [[ $last_head != "$head_now" ]]; then why="HEAD moved since the previous review"
    elif [[ -z $tree_now || -z $last_tree ]] || ! git cat-file -e "$last_tree^{tree}" 2>/dev/null; then why="no snapshot of the previous review"
    else recheck=1; fi
  fi
  {
    git diff "$BASE" -- "${PATHS[@]}"
    git ls-files --others --exclude-standard -z -- "${PATHS[@]}" |
      while IFS= read -r -d '' f; do git diff --no-index -- /dev/null "$f" || true; done
  } >"$TMP/diff.patch"

  if [[ ! -s "$TMP/diff.patch" ]]; then
    rm -f "$IN" "$OUT"
    echo "Nothing to review."
    exit 0
  fi

  # Contract files the change touches go in whole; the others are only named (the reviewer reads them
  # when the code uses their messages). The workflow rules (core.md) are left out: the reviewer's own
  # prompt carries the few that apply to code. A recheck counts only the changes since the previous review.
  ticket_protos=$( {
    git diff --name-only "$BASE" -- shared-specs/proto
    git ls-files --others --exclude-standard -- shared-specs/proto
  } | grep '\.proto$' | sort -u || true)
  if (( recheck )); then
    git diff "$last_tree" "$tree_now" -- "${PATHS[@]}" >"$TMP/delta.patch"
    changed_protos=$(git diff --name-only "$last_tree" "$tree_now" -- shared-specs/proto | grep '\.proto$' || true)
  else
    changed_protos=$ticket_protos
  fi

  {
    if (( recheck )); then
      echo "=== REVIEW ROUND 2: RECHECK ==="
      echo "The previous review of this ticket (the last \"### Review\" comment in the ticket below) asked for"
      echo "changes. Check that each of its BLOCKER and MAJOR findings is fixed, or has a \"Review disagreement\""
      echo "comment you accept, and review the changes since that review (diff at the end) for new problems."
      echo "Do not review the unchanged code again."
    fi
    stack_rules=$(bash "$SELF/scripts/stack.sh" rules 2>/dev/null)
    if [[ -n $stack_rules ]]; then
      echo "=== STACK RULES AND REVIEW CHECKLISTS (flow stack rules) ==="
      printf '%s\n' "$stack_rules"
    fi
    echo "=== PROJECT RULES (CLAUDE.md) ==="
    cat CLAUDE.md 2>/dev/null || true
    echo "=== TICKET #$N ==="
    bash "$SELF/scripts/ticket.sh" show "$N"
    echo "=== DECISIONS (flow ticket context $N --decisions) ==="
    bash "$SELF/scripts/ticket.sh" context "$N" --decisions 2>/dev/null || echo "(could not read the decisions)"
    if [[ -n $(ls shared-specs/proto/*.proto 2>/dev/null) ]]; then
      echo "=== CONTRACT (.proto) ==="
      unchanged="" earlier=""
      for f in shared-specs/proto/*.proto; do
        if grep -qxF -- "$f" <<<"$changed_protos"; then
          if (( recheck )); then echo "--- $f (changed since the previous review)"; else echo "--- $f (changed in this ticket)"; fi
          cat "$f"
        elif grep -qxF -- "$f" <<<"$ticket_protos"; then
          earlier="$earlier $f"
        else
          unchanged="$unchanged $f"
        fi
      done
      if [[ -n $earlier ]]; then
        echo "Contract files this ticket changed before the previous review (reviewed then; read them where a fix uses their messages):$earlier"
      fi
      if [[ -n $unchanged ]]; then echo "Unchanged contract files (read them if the code uses their messages):$unchanged"; fi
    fi
    if (( recheck )); then
      echo "=== FILES CHANGED IN THIS TICKET (context: read them only where a fix needs it) ==="
      git diff --stat "$BASE" "$tree_now" -- "${PATHS[@]}" || true
      echo "=== CHANGES SINCE THE PREVIOUS REVIEW ==="
      if [[ -s $TMP/delta.patch ]]; then cat "$TMP/delta.patch"; else echo "(no code changes since the previous review)"; fi
    else
      echo "=== DIFF ==="
      cat "$TMP/diff.patch"
    fi
  } >"$IN"
  rm -f "$OUT"
  if [[ -n $tree_now ]]; then echo "$head_now $tree_now" >"$PENDING"; else rm -f "$PENDING"; fi
  if (( recheck )); then
    model=$(bash "$SELF/scripts/model.sh" recheck 2>/dev/null || true)
    echo "Wrote $IN ($(wc -l <"$IN") lines): a recheck of the previous findings and the changes since."
    echo "Reviewer model: ${model:-sonnet}"
  else
    model=$(bash "$SELF/scripts/model.sh" reviewer 2>/dev/null || true)
    if [[ -n $why ]]; then echo "Full review ($why)."; fi
    echo "Wrote $IN ($(wc -l <"$IN") lines)."
    # A small change (review.small_lines=, default 150 changed lines; 0: off) that touches no contract (.proto)
    # and no database (.sql) file goes to a lighter model (model.small_review=, default sonnet), unless the
    # project chose the reviewer's model (model.reviewer=) and no model.small_review=.
    small_lines=$(sed -n 's/^review\.small_lines=//p' .flow/config 2>/dev/null | tr -d '\r' | tail -n1)
    if [[ $small_lines =~ ^[0-9]+$ ]]; then small_lines=$((10#$small_lines)); else small_lines=150; fi
    small_model=$(bash "$SELF/scripts/model.sh" small_review 2>/dev/null || true)
    if ((small_lines > 0)) && [[ -z $model || -n $small_model ]]; then
      changed=$(awk '/^diff --git / { h = 0 } /^@@/ { h = 1; next } h && /^[-+]/ { c++ } END { print c + 0 }' "$TMP/diff.patch")
      kept=$( {
        git diff --name-only "$BASE" -- "${PATHS[@]}"
        git ls-files --others --exclude-standard -- "${PATHS[@]}"
      } | grep -E '\.(proto|sql)$' | head -n1 || true)
      if ((changed <= small_lines)) && [[ -z $kept && -z $ticket_protos ]]; then
        model=${small_model:-sonnet}
        echo "A small change ($changed of at most $small_lines changed lines, review.small_lines=; no .proto or .sql file): a lighter model reviews it."
      fi
    fi
    if [[ -n $model ]]; then echo "Reviewer model: $model"; fi
  fi
  echo "Next: the flow:reviewer subagent on ticket $N."
  exit 0
fi

[[ -s $OUT ]] || { echo "$OUT missing: run the reviewer subagent first." >&2; exit 1; }
VERDICT="$(grep -oE 'VERDICT: [A-Z_]+' "$OUT" | tail -n1 || true)"
VERDICT="${VERDICT:-VERDICT: UNKNOWN}"
TMPC="$(mktemp)"
{ echo "### Review ($VERDICT)"; echo; cat "$OUT"; } >"$TMPC"
bash "$SELF/scripts/ticket.sh" log "$N" --file "$TMPC"
rm -f "$TMPC" "$IN" "$OUT"
if [[ $VERDICT == "VERDICT: PASS" ]]; then rm -f "$PENDING" "$LAST"
elif [[ -s $PENDING ]]; then mv "$PENDING" "$LAST"; fi
echo "$VERDICT"
[[ $VERDICT == "VERDICT: PASS" ]] || exit 2
