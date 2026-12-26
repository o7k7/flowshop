#!/usr/bin/env bash
# Adds the Supabase stack to a flow project (flow stack init / flow init --stack supabase). Never overwrites:
# supabase init when there is no supabase/ yet, the folders, a Backend section in ARCHITECTURE.md, the
# project's production wrappers as supabase.guard lines in .flow/config, gitignore lines, onboarding notes.
set -euo pipefail

SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT="${FLOW_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
cd "$ROOT"

if [[ -f supabase/config.toml ]]; then
  echo "  keep   supabase/ (existing project)"
elif command -v supabase >/dev/null 2>&1; then
  supabase init </dev/null >/dev/null && echo "  seed   supabase/config.toml (supabase init)"
else
  echo "  Supabase CLI missing: install it, then run flow stack init again (it runs supabase init)."
fi
for d in supabase/migrations supabase/functions supabase/tests; do mkdir -p "$d"; done

mkdir -p shared-specs
if ! grep -q '^## Backend (Supabase)' shared-specs/ARCHITECTURE.md 2>/dev/null; then
  [[ -f shared-specs/ARCHITECTURE.md ]] || printf '# Architecture\n' >shared-specs/ARCHITECTURE.md
  cat >>shared-specs/ARCHITECTURE.md <<'MD'

## Backend (Supabase)
- Database: Postgres with row level security on every table; schema changes only as new migrations in
  `supabase/migrations/`. Server logic: SQL functions (rpc) or edge functions in `supabase/functions/`.
- Clients use the anon key and the user's session; the service role key only in edge functions.
- Local stack (`flow stack supabase start`) for development and tests. Production is changed only by a
  person (migrations pushed, functions deployed, secrets set) after review; Claude is blocked from it.
MD
  echo "  added  shared-specs/ARCHITECTURE.md section \"Backend (Supabase)\""
fi

if [[ -f .flow/config ]]; then
  grep -q '^min\.flow-supabase=' .flow/config ||
    echo "min.flow-supabase=$(sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$SELF/.claude-plugin/plugin.json")" >>.flow/config
  if command -v python3 >/dev/null 2>&1; then
    python3 -I "$SELF/scripts/guard.py" --scan "$ROOT" | while IFS=$'\t' read -r prefix reason; do
      if ! grep -qxF "supabase.guard=$prefix" .flow/config; then
        echo "supabase.guard=$prefix" >>.flow/config
        echo "  guard  $prefix ($reason)"
      fi
    done
  fi
fi

touch .gitignore
for line in "supabase/.temp/" "supabase/.branches/" "supabase/functions/.env" ".env"; do
  grep -qxF -- "$line" .gitignore || echo "$line" >>.gitignore
done

if [[ -f ONBOARDING.md ]] && ! grep -q '^## Stack: Supabase' ONBOARDING.md; then
  cat >>ONBOARDING.md <<'MD'

## Stack: Supabase
1. Install the Supabase CLI, Docker and deno (https://supabase.com/docs/guides/local-development, https://docs.docker.com/get-docker, https://deno.com).
2. `flow stack supabase start` runs the local stack (the first start downloads the images); tests and
   development use it. `/flow:doctor` shows what is missing.
3. Production: Claude is blocked from changing the hosted project. The lead pushes migrations, deploys
   functions and sets secrets after review, using the commands the ticket names.
MD
  echo "  added  ONBOARDING.md section \"Stack: Supabase\""
fi
