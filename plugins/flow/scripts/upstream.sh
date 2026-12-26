#!/usr/bin/env bash
# Files an improvement for the shared flow plugins as a public issue in the flowshop repo (flow upstream).
# The issue is public: leave out the project's name, code, data and customers.
# Retros use it for changes the lead approved that belong in the plugins, not in one project.
# Usage: flow upstream "<title>" [--file <body.md>] [--repo <owner/repo>]
#   --file  the issue text: problem, evidence (ticket numbers), proposed change. Without it, stdin.
#   --repo  where to file it; default: upstream= in .flow/config, else $FLOW_UPSTREAM_REPO, else o7k7/flowshop
set -euo pipefail

SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT="${FLOW_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
cd "$ROOT"

usage() {
  sed -n '3,7p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//' >&2
  exit 1
}

TITLE=""
FILE=""
REPO=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --file) FILE="${2:?--file needs a path}"; shift 2 ;;
    --repo) REPO="${2:?--repo needs owner/repo}"; shift 2 ;;
    -h|--help) usage ;;
    -*) echo "Unknown option: $1" >&2; usage ;;
    *) [[ -z $TITLE ]] || usage; TITLE="$1"; shift ;;
  esac
done
[[ -n $TITLE ]] || usage
if [[ -z $REPO ]]; then
  REPO=$(sed -n 's/^upstream=//p' .flow/config 2>/dev/null | tr -d '\r' | tail -n1)
fi
REPO="${REPO:-${FLOW_UPSTREAM_REPO:-o7k7/flowshop}}"

if [[ -n $FILE ]]; then
  [[ -f $FILE ]] || { echo "No such file: $FILE" >&2; exit 1; }
  BODY=$(cat "$FILE")
else
  BODY=$(cat)
fi
[[ -n ${BODY//[[:space:]]/} ]] || { echo "The issue text is empty." >&2; exit 1; }

dup=$(gh issue list -R "$REPO" --state open --limit 200 --json number,title --jq '.[] | "\(.number)\t\(.title)"' \
  2>/dev/null | T="$TITLE" awk -F'\t' 'tolower($2) == tolower(ENVIRON["T"]) { print $1; exit }' || true)
if [[ -n $dup ]]; then
  echo "Already filed as $REPO#$dup. Add to it instead: gh issue comment $dup -R $REPO --body-file <file>" >&2
  exit 1
fi

version=$(sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$SELF/.claude-plugin/plugin.json")
stacks=$(sed -n 's/^stacks\{0,1\}=//p' .flow/config 2>/dev/null | tr -d '\r' | tail -n1)
tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT
printf '%s\n\n---\nFiled with `flow upstream` (flow %s%s).\n' \
  "$BODY" "$version" "${stacks:+, stacks: $stacks}" >"$tmp"

if ! url=$(gh issue create -R "$REPO" --title "$TITLE" --body-file "$tmp"); then
  echo "Could not create the issue in $REPO (no access?). File it by hand with the text in ${FILE:-the input}." >&2
  exit 1
fi
echo "Filed: $url"
