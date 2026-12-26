#!/usr/bin/env bash
# PreToolUse hook of flow-supabase: runs the production guard (guard.py). Without python3 it fails closed:
# every command that mentions supabase, psql or the Management API is blocked.
if command -v python3 >/dev/null 2>&1; then
  exec python3 -I "$(dirname "${BASH_SOURCE[0]}")/guard.py" "$@"
fi
input=$(cat)
if printf '%s' "$input" | grep -qiE 'supabase|psql|pg_restore'; then
  echo "flow-supabase: python3 is missing, so the production guard blocks every command that mentions supabase or psql. Install Python 3." >&2
  exit 2
fi
exit 0
