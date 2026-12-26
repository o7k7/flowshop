#!/usr/bin/env bash
# Checks that this machine and project are ready for the flow workflow and says what to fix. Read-only,
# apart from refreshing shared-specs/OPEN-QUESTIONS.md. Stack checks come from the stack plugins
# (flow stack doctor), extension checks from the extension plugins (flow ext doctor).
# Usage: flow doctor [--quick] [--brief]
#   --quick  skip slow checks (test runs)
#   --brief  print only problems (used by the SessionStart hook)
set -uo pipefail

QUICK=0
BRIEFM=0
for a in "$@"; do
  case "$a" in
    --quick) QUICK=1 ;;
    --brief) BRIEFM=1 ;;
    -h|--help) sed -n '5,7p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown argument: $a. Usage: flow doctor [--quick] [--brief]" >&2; exit 1 ;;
  esac
done

# The project is the git repository Claude (or you) works in.
ROOT="${FLOW_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
export PATH="$HOME/.local/bin:$PATH"

bad=0
warns=0
ok() { [[ $BRIEFM -eq 1 ]] || printf '  ok    %s\n' "$1"; }
fail() { printf '  FAIL  %s\n        -> %s\n' "$1" "$2"; bad=$((bad + 1)); }
warn() { printf '  warn  %s\n        -> %s\n' "$1" "$2"; warns=$((warns + 1)); }
info() { [[ $BRIEFM -eq 1 ]] || printf '  info  %s\n' "$1"; }
section() { [[ $BRIEFM -eq 1 ]] || echo "$1"; }
have() { command -v "$1" >/dev/null 2>&1; }
INSTALL_HINT="install it (see ONBOARDING.md)"

conf() { sed -n "s/^$1=//p" .flow/config 2>/dev/null | tr -d '\r' | head -n1; }
# version_lt A B: true when version A is older than B (numeric parts, e.g. 0.9.0 < 0.10.0).
version_lt() {
  awk -v a="$1" -v b="$2" 'BEGIN { n = split(a, x, "."); m = split(b, y, "."); if (m > n) n = m
    for (i = 1; i <= n; i++) { if (x[i] + 0 < y[i] + 0) exit 0; if (x[i] + 0 > y[i] + 0) exit 1 } exit 1 }'
}
VERSION=$(sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$SELF/.claude-plugin/plugin.json")
TYPE=$(conf type)
STACKS=$(bash "$SELF/scripts/stack.sh" list | tr '\n' ' ')

section "Tools"
for t in git gh claude; do
  if have "$t"; then ok "$t"; else fail "$t missing" "$INSTALL_HINT"; fi
done

section "Accounts"
if [[ -n ${ANTHROPIC_API_KEY:-} ]]; then
  warn "ANTHROPIC_API_KEY is set" "unset it, or Claude Code may bill the API instead of your Pro plan"
else
  ok "ANTHROPIC_API_KEY not set (Claude Code uses your Pro login)"
fi
info "Claude: run 'claude', then /status must show your Claude Pro account (/login if not)"
if [[ -n $(git config user.name) && -n $(git config user.email) ]]; then
  ok "git identity: $(git config user.name) <$(git config user.email)>"
else
  fail "git user.name / user.email not set" "git config --global user.name 'Your Name'; git config --global user.email you@example.com"
fi

if grep -q '^model\.' .flow/config 2>/dev/null; then
  section "Subagent models"
  if bad=$(bash "$SELF/scripts/model.sh" 2>/dev/null | grep 'invalid'); then
    fail "unknown model in .flow/config: $(printf '%s' "$bad" | tr -s ' ' | paste -sd, -)" "use opus, sonnet, haiku or fable (model.<agent>=)"
  else
    ok "subagent models: $(grep '^model\.' .flow/config | tr -d '\r' | sed 's/^model\.//' | paste -sd, - | sed 's/,/, /g')"
  fi
fi

approval=$(sed -n 's/^spec\.approval=//p' .flow/config 2>/dev/null | tr -d '\r' | tail -n1)
if [[ -n $approval ]]; then
  section "Spec approval"
  case "$approval" in
    lead) ok "spec approval: the lead's (/flow:approve N)" ;;
    auto) ok "spec approval: automatic (spec.approval=auto): specs without open questions skip the lead's review" ;;
    *) fail "spec.approval=$approval in .flow/config" "use lead (the default: the lead approves each spec) or auto" ;;
  esac
fi

section "GitHub"
if have gh && gh auth status >/dev/null 2>&1; then
  ok "gh logged in as $(gh api user --jq .login 2>/dev/null)"
  perm=$(gh repo view --json viewerPermission --jq .viewerPermission 2>/dev/null || true)
  case "$perm" in
    ADMIN|MAINTAIN|WRITE) ok "repo $(gh repo view --json nameWithOwner --jq .nameWithOwner) ($perm)" ;;
    "") fail "no GitHub repo found for this folder" "clone the team repo, or (lead) gh repo create <name> --private --source . --push" ;;
    *) fail "repo access is $perm" "ask the owner for write access (Settings -> Collaborators)" ;;
  esac
  if [[ -n $perm ]]; then
    n=$(gh label list --limit 200 --json name --jq '[.[].name | select(startswith("status:"))] | length' 2>/dev/null || echo 0)
    if (( n >= 7 )); then ok "ticket labels present"; else warn "ticket labels missing" "flow ticket init (once per repo)"; fi
    if grep -q '<!-- STATUS:BEGIN' shared-specs/BRIEF.md 2>/dev/null; then
      warn "BRIEF.md still holds the old generated Status block (merge conflicts on every branch)" \
        "the lead runs flow upgrade once on main and commits the result"
    fi
    qline=$(bash "$SELF/scripts/ticket.sh" questions 2>/dev/null || true)
    q=$(printf '%s' "$qline" | grep -oE '^[0-9]+' || true)
    dq=$(printf '%s' "$qline" | grep -oE '[0-9]+ decision' | grep -oE '^[0-9]+' || true)
    if (( ${q:-0} > 0 )); then
      warn "$q open question(s) waiting for an answer" "see shared-specs/OPEN-QUESTIONS.md (the lead answers them)"
    else
      ok "no open questions"
    fi
    if (( ${dq:-0} > 0 )); then
      ok "$dq decision(s) made while implementing, for the lead to confirm or change (OPEN-QUESTIONS.md)"
    fi
  fi
else
  fail "gh not logged in" "gh auth login"
fi

section "Project"
MIN=$(conf min.flow)
if [[ -n $MIN ]] && version_lt "$VERSION" "$MIN"; then
  fail "flow plugin $VERSION is older than this project needs ($MIN)" \
    "claude plugin marketplace update flowshop && claude plugin update flow@flowshop, then restart claude"
else
  ok "flow plugin $VERSION${MIN:+ (project needs $MIN)}"
fi
if [[ ! -f .flow/config ]]; then
  fail "this repo is not set up for flow (.flow/config missing)" "lead: run /flow:init in claude"
else
  EXTS=$(bash "$SELF/scripts/ext.sh" list | paste -sd' ' -)
  ok "flow project: type ${TYPE:-?}, stacks ${STACKS:-none}${EXTS:+, extensions $EXTS}"
fi
# A brief section counts as filled once it has text outside the template's <!-- --> placeholders.
# The required sections depend on the product type.
case "$TYPE" in
  game) REQUIRED="Pitch|Player fantasy|Core loop" ;;
  app) REQUIRED="Problem|Users|Core flows" ;;
  *) REQUIRED="" ;;
esac
if [[ -n $REQUIRED && -f shared-specs/BRIEF.md ]]; then
  empty=$(awk -v req="$REQUIRED" '
    BEGIN { n = split(req, r, "|"); for (i = 1; i <= n; i++) want[r[i]] = 1 }
    function strip(line,   e) {
      while (match(line, /<!--/)) {
        e = index(substr(line, RSTART), "-->")
        if (!e) return substr(line, 1, RSTART - 1)
        line = substr(line, 1, RSTART - 1) substr(line, RSTART + e + 2)
      }
      return line
    }
    /^## / { if (sec != "" && want[sec] && !filled[sec]) out = out (out ? ", " : "") sec
             sec = substr($0, 4); next }
    sec != "" { if (strip($0) ~ /[^[:space:]]/) filled[sec] = 1 }
    END { if (sec != "" && want[sec] && !filled[sec]) out = out (out ? ", " : "") sec; print out }
  ' shared-specs/BRIEF.md)
  if [[ -z $empty ]]; then
    ok "BRIEF.md filled in"
  else
    warn "BRIEF.md not filled in yet (empty: $empty)" "lead: in claude run /flow:brief (interview, or /flow:brief shared-specs/brief-source.pdf)"
  fi
fi

# Extension checks, from the extension plugins (each one's own SessionStart hook reports them at session start,
# where a hook does not see the other plugins' bin/ on PATH).
if [[ -z ${FLOW_SKIP_STACK:-} ]]; then
  args=()
  if (( QUICK )); then args+=(--quick); fi
  if (( BRIEFM )); then args+=(--brief); fi
  out=$(bash "$SELF/scripts/ext.sh" doctor ${args[@]+"${args[@]}"} 2>&1 || true)
  if [[ -n $out ]]; then printf '%s\n' "$out"; fi
  bad=$((bad + $(printf '%s\n' "$out" | grep -c '^  FAIL' || true)))
  warns=$((warns + $(printf '%s\n' "$out" | grep -c '^  warn' || true)))
fi

# Stack checks, from the stack plugins (each stack's own SessionStart hook reports them at session start).
if [[ -n ${STACKS// /} && -z ${FLOW_SKIP_STACK:-} ]]; then
  args=()
  if (( QUICK )); then args+=(--quick); fi
  if (( BRIEFM )); then args+=(--brief); fi
  out=$(bash "$SELF/scripts/stack.sh" doctor ${args[@]+"${args[@]}"} 2>&1 || true)
  if [[ -n $out ]]; then printf '%s\n' "$out"; fi
  bad=$((bad + $(printf '%s\n' "$out" | grep -c '^  FAIL' || true)))
  warns=$((warns + $(printf '%s\n' "$out" | grep -c '^  warn' || true)))
fi

if [[ $BRIEFM -eq 1 ]]; then
  if (( bad + warns == 0 )); then echo "Setup check: all ok."; fi
  if (( bad )); then echo "Setup check: $bad problem(s). Guide the dev through them (ONBOARDING.md order) before other work."; fi
  exit 0
fi
echo
if (( bad )); then echo "$bad problem(s) to fix."; exit 1; fi
echo "Ready. Next: /flow:board"
