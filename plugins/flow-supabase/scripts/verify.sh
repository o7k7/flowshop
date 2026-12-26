#!/usr/bin/env bash
# flow verify for the Supabase stack. Everything runs against this machine's local stack, never production.
#   check   type-check the edge functions (deno check)
#   data    nothing (game data belongs to the frontend stack)
#   test    local stack running? apply new migrations (supabase migration up --local), database tests in
#           supabase/tests (pgTAP files with supabase test db; plain SQL scripts with psql), function tests (files with Deno.test: deno test; script-style *_test.ts: deno run,
#           exit code decides; all of them run, then the failed ones are listed), generated types up to date (supabase.types=<file> in .flow/config)
#   build   nothing: deploys change production and are run by a person
# Also: start | stop | status | types. Exit codes: 0 ok, 1 failed, 3 cannot run (see the message).
set -uo pipefail

ROOT="${FLOW_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
cd "$ROOT"
export PATH="$PATH:$HOME/.deno/bin:$HOME/.local/bin"  # fallbacks; the PATH the dev set wins
conf() { sed -n "s/^$1=//p" .flow/config 2>/dev/null | tr -d '\r' | tail -n1; }
step() { echo; echo "== $*"; }
have() { command -v "$1" >/dev/null 2>&1; }

need_cli() {
  have supabase || { echo "Supabase CLI missing: install it (https://supabase.com/docs/guides/local-development/cli/getting-started)." >&2; exit 3; }
  [[ -f supabase/config.toml ]] || { echo "No supabase/config.toml: run flow stack init (supabase init)." >&2; exit 3; }
}
need_running() {
  need_cli
  if ! have docker || ! docker info >/dev/null 2>&1; then
    echo "Docker is not running; the local Supabase stack needs it. Start Docker, then flow stack supabase start." >&2
    exit 3
  fi
  if ! supabase status >/dev/null 2>&1; then
    echo "The local Supabase stack is not running: flow stack supabase start (the first start downloads the images)." >&2
    exit 3
  fi
}

# Edge function entry files and tests
functions() { find supabase/functions -mindepth 2 -maxdepth 2 -name 'index.ts' -not -path '*/_*' 2>/dev/null | sort; }
deno_tests() {
  find supabase/functions supabase/tests \( -name '*_test.ts' -o -name '*.test.ts' \) -not -path '*/node_modules/*' 2>/dev/null | sort
}
sql_tests() { find supabase/tests -name '*.sql' 2>/dev/null | sort; }
is_pgtap() { grep -qiE '(^|[^a-z_])(plan|no_plan)[[:space:]]*\(|select[[:space:]]+\*[[:space:]]+from[[:space:]]+finish' "$1"; }

# run_sql <file>: a plain SQL test script against the local database (psql, or psql inside the db container)
run_sql() {
  local port pid
  port=$(awk '/^\[db\]/ { d = 1; next } /^\[/ { d = 0 } d && /^port[[:space:]]*=/ { gsub(/[^0-9]/, ""); print; exit }' supabase/config.toml)
  if have psql; then
    psql "postgresql://postgres:postgres@127.0.0.1:${port:-54322}/postgres" -v ON_ERROR_STOP=1 -q -f "$1"
  else
    pid=$(sed -n 's/^project_id[[:space:]]*=[[:space:]]*"\(.*\)".*/\1/p' supabase/config.toml | head -n1)
    docker exec -i "supabase_db_$pid" psql -U postgres -d postgres -v ON_ERROR_STOP=1 -q <"$1"
  fi
}

check_types() {
  local file tmp
  file=$(conf supabase.types)
  [[ -n $file ]] || return 0
  tmp=$(mktemp)
  supabase gen types typescript --local >"$tmp" 2>/dev/null || { echo "could not generate types from the local database"; rm -f "$tmp"; return 1; }
  if cmp -s "$tmp" "$file"; then echo "types: $file is up to date"; rm -f "$tmp"; return 0; fi
  rm -f "$tmp"
  echo "types: $file does not match the local database. Regenerate: flow stack supabase types"
  return 1
}

mode="${1:-}"
case "$mode" in
  check)
    fns=$(functions)
    if [[ -z $fns ]]; then echo "(no edge functions to check)"; exit 0; fi
    have deno || { echo "deno missing (edge functions are type-checked with it): https://deno.com, or ./install.sh --stack supabase" >&2; exit 3; }
    step "deno check (edge functions)"
    # shellcheck disable=SC2086
    deno check $fns || exit 1 ;;
  data) echo "(supabase: no data step)" ;;
  test)
    need_running
    step "apply new migrations to the local database"
    supabase migration up --local || exit 1
    pgtap=""
    scripts=""
    for f in $(sql_tests); do if is_pgtap "$f"; then pgtap="$pgtap $f"; else scripts="$scripts $f"; fi; done
    if [[ -n $pgtap ]]; then
      step "database tests (pgTAP: supabase test db)"
      # shellcheck disable=SC2086
      supabase test db $pgtap || exit 1
    fi
    failed=""
    for f in $scripts; do
      step "SQL test script $f (local database)"
      run_sql "$f" || { echo "FAILED: $f"; failed="$failed $f"; }
    done
    t=$(deno_tests)
    if [[ -n $t ]]; then
      have deno || { echo "deno missing for the function tests: https://deno.com, or ./install.sh --stack supabase" >&2; exit 3; }
      unit=""
      for f in $t; do
        if grep -q 'Deno\.test' "$f"; then unit="$unit $f"; continue; fi
        step "test script $f (deno run)"
        deno run -A "$f" || { echo "FAILED: $f"; failed="$failed $f"; }
      done
      if [[ -n $unit ]]; then
        step "function tests (deno test)"
        # shellcheck disable=SC2086
        deno test -A $unit || failed="$failed (deno test)"
      fi
    fi
    if [[ -n $failed ]]; then
      echo
      echo "Failed:"
      printf '  %s\n' $failed
      exit 1
    fi
    if [[ -n $(conf supabase.types) ]]; then step "generated types"; check_types || exit 1; fi ;;
  build) echo "(supabase: nothing to build; deploys change production and are run by a person)" ;;
  start) need_cli; supabase start ;;
  stop) need_cli; supabase stop ;;
  status) need_cli; supabase status ;;
  types)
    need_running
    file=$(conf supabase.types)
    [[ -n $file ]] || { echo "Set supabase.types=<file> in .flow/config (e.g. supabase/types.ts)." >&2; exit 1; }
    supabase gen types typescript --local >"$file" && echo "wrote $file" ;;
  *) echo "Usage: flow verify check|data|test|build" >&2; exit 1 ;;
esac
