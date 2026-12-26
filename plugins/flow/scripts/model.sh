#!/usr/bin/env bash
# The model a project chose for one of the flow subagents (flow model).
#   flow model <agent>   prints the model set as model.<agent>= in .flow/config, or nothing (the agent's own default)
#   flow model           every flow subagent with its model for this project
# Agents: architect, reviewer, researcher, auditor, recheck (the reviewer's recheck after a review that asked
# for changes; default sonnet), small_review (the reviewer on a small change, see flow review; default sonnet),
# and those of the extension plugins . Models: opus, sonnet, haiku, fable.
# Example .flow/config line: model.architect=sonnet
set -uo pipefail

ROOT="${FLOW_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
EXT_AGENTS=$(bash "$SELF/scripts/ext.sh" agents)  # "<agent> <default model>" lines
AGENTS="architect reviewer researcher auditor recheck small_review $(awk '{ print $1 }' <<<"$EXT_AGENTS" | paste -sd' ' -)"
AGENTS="${AGENTS% }"
MODELS="opus sonnet haiku fable"

conf() { sed -n "s/^$1=//p" "$ROOT/.flow/config" 2>/dev/null | tr -d '\r' | tail -n1 | tr '[:upper:]' '[:lower:]'; }
default_of() {
  # No agent file: the reviewer, run by flow review.
  if [[ $1 == recheck || $1 == small_review ]]; then echo sonnet; return; fi
  if [[ -f $SELF/agents/$1.md ]]; then sed -n 's/^model: *//p' "$SELF/agents/$1.md" | head -n1
  else awk -v a="$1" '$1 == a { print $2; exit }' <<<"$EXT_AGENTS"; fi
}

check() { # check <agent>: the configured model, validated
  local m
  m=$(conf "model.$1")
  [[ -z $m ]] && return 0
  if [[ " $MODELS " != *" $m "* ]]; then
    echo "model.$1=$m in .flow/config is not one of: $MODELS" >&2
    return 1
  fi
  echo "$m"
}

case "${1:-}" in -h|--help) sed -n '2,8p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;; esac
[[ $# -le 1 ]] || { echo "Usage: flow model [agent]" >&2; exit 1; }
if [[ $# -eq 0 ]]; then
  for a in $AGENTS; do
    m=$(check "$a") || m="(invalid: $(conf "model.$a"))"
    printf '%-12s %s\n' "$a" "${m:-$(default_of "$a") (default)}"
  done
  exit 0
fi
[[ " $AGENTS " == *" $1 "* ]] || { echo "Unknown agent '$1' (agents: $AGENTS)" >&2; exit 1; }
check "$1"
