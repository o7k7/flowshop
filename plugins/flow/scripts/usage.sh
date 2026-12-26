#!/usr/bin/env bash
# Token use and API-equivalent cost of this project's Claude Code sessions on this machine (flow usage),
# from the transcripts Claude Code keeps in ~/.claude/projects (about 30 days). Read-only; totals only.
#   flow usage                    one row per flow command run: cost of the main session and each subagent,
#                                 images read (screenshots), flow verify and flow ticket show output size
#   flow usage --by ticket        the same per ticket (spec, approve, implement... together)
#   flow usage --by session       per session: by hand or by flow loop, flow version, Claude Code's own total
#   flow usage --by version       per flow version: tickets, cost, median cost per ticket (before/after a change)
#   options: --via loop|hand, --days N | --since YYYY-MM-DD, --ticket N, --json, --dir <transcript folder>
set -euo pipefail

SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT="${FLOW_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
case "${1:-}" in -h|--help|help) sed -n '2,9p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;; esac
command -v python3 >/dev/null 2>&1 || { echo "python3 is missing (flow usage needs it)." >&2; exit 3; }
exec python3 -I "$SELF/scripts/usage.py" --project "$ROOT" "$@"
