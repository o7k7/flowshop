#!/usr/bin/env bash
# PreToolUse hook of the flow plugin: blocks the project's guard= commands (guard.py). Without python3 it
# fails closed for projects that list guards: a command containing a listed prefix is blocked.
dir="$(dirname "${BASH_SOURCE[0]}")"
if command -v python3 >/dev/null 2>&1; then
  exec python3 -I "$dir/guard.py" "$@"
fi
input=$(cat)
cfg="${CLAUDE_PROJECT_DIR:-$PWD}/.flow/config"
[[ -f $cfg ]] || exit 0
while IFS= read -r p; do
  [[ -n $p ]] || continue
  if printf '%s' "$input" | grep -qF -- "$p"; then
    echo "flow: python3 is missing, so commands mentioning the guarded \"$p\" are blocked. Install Python 3." >&2
    exit 2
  fi
done < <(sed -n 's/^guard=//p' "$cfg" | tr -d '\r')
exit 0
