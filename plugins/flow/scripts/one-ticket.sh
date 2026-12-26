#!/usr/bin/env bash
# PreToolUse hook of the flow plugin: one ticket per session (one-ticket.py stops, once, a session with a big
# context that starts another ticket). A nudge, not a guard: without python3, or on any error, the command runs.
set -euo pipefail
input=$(cat)
case "$input" in *"flow ticket claim"* | *"flow ticket branch"*) ;; *) exit 0 ;; esac
command -v python3 >/dev/null 2>&1 || exit 0
printf '%s' "$input" | python3 -I "$(dirname "${BASH_SOURCE[0]}")/one-ticket.py"
