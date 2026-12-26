#!/usr/bin/env bash
# Stack part of the setup check for Supabase: production guard, CLI, Docker, deno, project files,
# production wrappers not listed in .flow/config. Same output format as flow doctor.
# Usage: flow stack doctor [--quick] [--brief]
set -uo pipefail

QUICK=0
BRIEFM=0
for a in "$@"; do case "$a" in --quick) QUICK=1 ;; --brief) BRIEFM=1 ;; esac; done
ROOT="${FLOW_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
export PATH="$PATH:$HOME/.deno/bin:$HOME/.local/bin"  # fallbacks; the PATH the dev set wins
ok() { [[ $BRIEFM -eq 1 ]] || printf '  ok    %s\n' "$1"; }
fail() { printf '  FAIL  %s\n        -> %s\n' "$1" "$2"; }
warn() { printf '  warn  %s\n        -> %s\n' "$1" "$2"; }
section() { [[ $BRIEFM -eq 1 ]] || echo "$1"; }
have() { command -v "$1" >/dev/null 2>&1; }
conf() { sed -n "s/^$1=//p" .flow/config 2>/dev/null | tr -d '\r' | tail -n1; }

section "Stack: Supabase"
version=$(sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$SELF/.claude-plugin/plugin.json")
min=$(conf min.flow-supabase)
if [[ -n $min ]] && awk -v a="$version" -v b="$min" 'BEGIN { n = split(a, x, "."); m = split(b, y, "."); if (m > n) n = m
    for (i = 1; i <= n; i++) { if (x[i] + 0 < y[i] + 0) exit 0; if (x[i] + 0 > y[i] + 0) exit 1 } exit 1 }'; then
  fail "flow-supabase plugin $version is older than this project needs ($min)" \
    "claude plugin marketplace update flowshop && claude plugin update flow-supabase@flowshop, then restart claude"
else
  ok "flow-supabase plugin $version${min:+ (project needs $min)}"
fi

if have python3 && python3 -I "$SELF/scripts/guard.py" --check "supabase db push" >/dev/null; then
  fail "production guard not working" "reinstall the flow-supabase plugin"
elif have python3; then
  ok "production guard active (Claude cannot change the hosted project)"
else
  fail "python3 missing: the production guard blocks every supabase command" "install Python 3"
fi

if have supabase; then ok "Supabase CLI $(supabase --version 2>/dev/null | head -n1)"
else fail "Supabase CLI missing" "https://supabase.com/docs/guides/local-development/cli/getting-started"; fi
if [[ -f supabase/config.toml ]]; then ok "supabase/config.toml"; else fail "no supabase/config.toml" "flow stack init (runs supabase init)"; fi
if [[ -f supabase/.temp/project-ref ]]; then
  ok "linked to project $(cat supabase/.temp/project-ref) (production commands are for people only)"
fi
if have docker && docker info >/dev/null 2>&1; then ok "Docker running"
elif have docker; then warn "Docker is not running (the local stack and flow verify test need it)" "start Docker"
else warn "Docker missing (the local stack and flow verify test need it)" "install Docker: https://docs.docker.com/get-docker/"; fi
if [[ -n $(find supabase/functions -name '*.ts' 2>/dev/null | head -n1) ]]; then
  if have deno; then ok "deno $(deno --version 2>/dev/null | head -n1 | awk '{print $2}')"
  else warn "deno missing (edge functions are checked and tested with it)" "https://deno.com"; fi
fi
file=$(conf supabase.types)
if [[ -n $file && ! -f $file ]]; then warn "supabase.types=$file does not exist" "flow stack supabase types"; fi

if ((QUICK == 0)) && have python3; then
  listed=$(sed -n 's/^supabase\.guard=//p' .flow/config 2>/dev/null | tr -d '\r')
  missing=$(python3 -I "$SELF/scripts/guard.py" --scan "$ROOT" | cut -f1 | while IFS= read -r p; do
    grep -qxF -- "$p" <<<"$listed" || echo "$p"
  done)
  if [[ -n $missing ]]; then
    warn "project commands that change production are not guarded: $(printf '%s' "$missing" | paste -sd, - | sed 's/,/, /g')" \
      "flow stack init adds them to .flow/config (supabase.guard=...)"
  else
    ok "project scripts: no unguarded production commands"
  fi
fi
