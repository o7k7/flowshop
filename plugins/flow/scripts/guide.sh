#!/usr/bin/env bash
# The steps of a /flow command, or the designer role, for a command that does another one's steps (flow guide).
# Usage: flow guide designer | <command>     e.g. flow guide kickoff
# Prints the core plugin's text, then what the project's extension plugins add to it (flow ext guide).
set -euo pipefail

SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
case "${1:-}" in
  ""|-h|--help) sed -n '2,4p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; [[ -n ${1:-} ]] && exit 0; exit 1 ;;
esac
[[ $# -eq 1 && $1 =~ ^[a-z]+$ ]] || { echo "Usage: flow guide designer | <command>" >&2; exit 1; }
if [[ $1 == designer ]]; then f="$SELF/roles/designer.md"; else f="$SELF/commands/$1.md"; fi
[[ -f $f ]] || { echo "No /flow command '$1' (see: ls $SELF/commands)" >&2; exit 1; }
# Without the front matter, and with the plugin's path in place of Claude Code's variable.
awk 'NR == 1 && /^---/ { fm = 1; next } fm && /^---/ { fm = 0; next } !fm' "$f" | sed "s|\${CLAUDE_PLUGIN_ROOT}|$SELF|g"
add=$(bash "$SELF/scripts/ext.sh" guide "$1")
if [[ -n $add ]]; then printf '\n%s\n' "$add"; fi
