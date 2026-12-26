#!/usr/bin/env bash
# The project's extension plugins (flow ext). A stack plugin builds and tests the project's code; an extension adds
# tools and commands around it.
# A project names them in .flow/config:   extensions=<name>
# An extension plugin flow-<name> ships bin/flow-ext-<name>; README.md "Writing an extension" lists its verbs.
#
#   flow ext list                  the project's extensions
#   flow ext available             the extensions enabled in this session
#   flow ext bundled [names]       those of the names (default: the project's) that are in this marketplace
#   flow ext add <name>            add one to this project: .flow/config, its files, then flow upgrade
#   flow ext init                  add the files of the project's extensions (only missing ones)
#   flow ext tools                 the tools they add, run as flow <tool> (every enabled extension)
#   flow ext guide <command>       what they add to a /flow command, e.g. kickoff (nothing without one)
#   flow ext due                   their reminders for the board
#   flow ext doctor [--quick] [--brief]   their setup checks
#   flow ext permissions           the permission rules they need: "allow <rule>" and "ask <rule>" lines
#   flow ext agents                their subagents: "<agent> <default model>" lines
#   flow ext before-verify <step>  what they run before flow verify's steps (exit 3: an extension could not run)
set -uo pipefail

SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT="${FLOW_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
cd "$ROOT"
export FLOW_ROOT="$SELF"   # extensions call core scripts through it

usage() {
  awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "${BASH_SOURCE[0]}" >&2
  exit 1
}
conf() { sed -n "s/^$1=//p" .flow/config 2>/dev/null | tr -d '\r' | tail -n1; }
have_ext() { command -v "flow-ext-$1" >/dev/null 2>&1; }
# The extensions of this marketplace; any other comes from a marketplace of its own.
BUNDLED=" "
install_msg() {
  if [[ $BUNDLED == *" $1 "* ]]; then echo "claude plugin install flow-$1@flowshop, then restart claude"
  else echo "install flow-$1 from its own marketplace (claude plugin install flow-$1@<marketplace>), then restart claude"; fi
}
missing_msg() { echo "the flow-$1 plugin is not enabled: $(install_msg "$1")"; }

exts() {
  printf '%s\n' $(conf extensions | tr ',' ' ') | sed '/^$/d'
}
available() {
  compgen -c flow-ext- | sed -E 's/^flow-ext-//; s/\.(sh|exe|cmd)$//' | grep -E '^[a-z][a-z0-9-]*$' | sort -u
  return 0
}

# run_verb <extension> <verb> [args]: its output and exit code. One without the verb exits 2: that adds nothing.
run_verb() {
  local e="$1" out rc
  shift
  out=$("flow-ext-$e" "$@" 2>&1); rc=$?
  if (( rc != 2 )) && [[ -n $out ]]; then printf '%s\n' "$out"; fi
  return "$rc"
}

# each <verb> [args]: the verb in every extension of the project that is enabled here.
each() {
  local e out rc
  for e in $(exts); do
    have_ext "$e" || continue
    out=$("flow-ext-$e" "$@" 2>/dev/null); rc=$?
    if (( rc == 0 )) && [[ -n $out ]]; then printf '%s\n' "$out"; fi
  done
  return 0
}

# What the extensions add to a /flow command. Claude follows this text, so a part that is missing is said here:
# the command would go on without those steps, and nobody would notice.
cmd_guide() {
  local e out rc
  for e in $(exts); do
    if ! have_ext "$e"; then
      printf '## From flow-%s: missing\nThis project uses flow-%s, but %s.\nIts part of this command is missing: stop here and tell the lead.\n' \
        "$e" "$e" "$(missing_msg "$e")"
      if before_split; then
        echo "(A project that uses none of its tools: the lead adds a line extensions= to .flow/config.)"
      fi
      continue
    fi
    out=$("flow-ext-$e" guide "$1" 2>/dev/null); rc=$?
    case $rc in
      0) if [[ -n $out ]]; then printf '%s\n' "$out"; fi ;;
      2) ;;
      *) printf '## From flow-%s: missing\nflow-ext-%s guide %s failed (exit %s), so its part of this command is missing: stop here and tell the lead.\n' \
           "$e" "$e" "$1" "$rc" ;;
    esac
  done
}

cmd_due() {
  local e
  for e in $(exts); do
    have_ext "$e" || echo "No reminders from flow-$e: $(missing_msg "$e")."
  done
  each due
}

cmd_doctor() {
  local e rule miss settings
  for e in $(exts); do
    if ! have_ext "$e"; then
      printf '  FAIL  %s\n        -> %s\n' "flow-$e plugin not enabled" "$(install_msg "$e")"
      continue
    fi
    run_verb "$e" doctor "$@"
    # What spends money or changes something outside the project asks first. Its rules reach a project through flow
    # upgrade; one it moved to "allow" or keeps in its local settings is the project's own choice.
    [[ -f .claude/settings.json ]] || continue
    settings=$(cat .claude/settings.json .claude/settings.local.json 2>/dev/null)
    miss=""
    while read -r rule; do
      [[ -z $rule || $settings == *"\"$rule\""* ]] || miss="$miss${miss:+, }$rule"
    done < <("flow-ext-$e" permissions 2>/dev/null | tr -d '\r' | sed -n 's/^ask //p')
    if [[ -n $miss ]]; then
      printf '  FAIL  %s\n        -> %s\n' ".claude/settings.json does not ask before what flow-$e must ask for: $miss" "the lead runs flow upgrade on main"
    fi
  done
}

cmd_init() {
  local e rc
  for e in $(exts); do
    echo
    echo "Extension files ($e):"
    if have_ext "$e"; then
      run_verb "$e" init; rc=$?
      case $rc in
        0) ;;
        2) echo "  none" ;;
        *) echo "flow-ext-$e init failed (exit $rc)." >&2; return 1 ;;
      esac
    else
      # flow ext add, not flow ext init: it also adds the permission rules the extension asks for.
      echo "  Not added yet: $(missing_msg "$e"),"
      echo "  and run: flow ext add $e"
    fi
  done
  return 0
}

cmd_add() {
  local e="$1" cur
  [[ -f .flow/config ]] || { echo "Not a flow project (no .flow/config). Set it up with /flow:init." >&2; exit 1; }
  [[ $e =~ ^[a-z][a-z0-9-]*$ ]] || { echo "Not an extension name: $e" >&2; exit 1; }
  have_ext "$e" || { echo "Cannot add $e: $(missing_msg "$e")" >&2; exit 3; }
  cur=$(exts | tr '\n' ' ')
  if [[ " $cur " == *" $e "* ]] && ! before_split; then
    echo "  keep   .flow/config (extensions=${cur% })"
  else
    [[ " $cur " == *" $e "* ]] || cur="$cur$e "
    if grep -q '^extensions=' .flow/config; then
      sed -i.bak "s|^extensions=.*|extensions=${cur% }|" .flow/config && rm -f .flow/config.bak
    else
      [[ -z $(tail -c1 .flow/config) ]] || echo >>.flow/config
      echo "extensions=${cur% }" >>.flow/config
    fi
    echo "  .flow/config: extensions=${cur% }"
  fi
  cmd_init || { echo "Not finished: fix that, then run flow ext add $e again." >&2; exit 1; }
  echo
  bash "$SELF/scripts/upgrade.sh"
}

cmd_before_verify() {
  local e rc worst=0
  for e in $(exts); do
    if ! have_ext "$e"; then
      echo "$e: its checks before verify did not run: $(missing_msg "$e")" >&2
      worst=3
      continue
    fi
    run_verb "$e" before-verify "$1"; rc=$?
    case $rc in
      0|2) ;;
      3) worst=3 ;;
      *) return 1 ;;
    esac
  done
  return "$worst"
}

cmd="${1:-}"
shift || true
# -h / --help anywhere: usage only, nothing run.
for a in "$cmd" "$@"; do
  case "$a" in -h|--help) (usage) 2>&1 || true; exit 0 ;; esac
done
case "$cmd" in list|available|tools|due|init|permissions|agents) [[ $# -eq 0 ]] || usage ;; esac
case "$cmd" in
  list) exts ;;
  available) available ;;
  bundled)
    [[ $# -gt 0 ]] || set -- $(exts)
    for e in "$@"; do if [[ $BUNDLED == *" $e "* ]]; then echo "$e"; fi; done ;;
  add) [[ $# -eq 1 ]] || usage; cmd_add "$1" ;;
  init) cmd_init ;;
  tools) for e in $(available); do "flow-ext-$e" tools 2>/dev/null || true; done ;;
  guide) [[ $# -eq 1 ]] || usage; cmd_guide "$1" ;;
  doctor) cmd_doctor "$@" ;;
  before-verify) [[ $# -eq 1 ]] || usage; cmd_before_verify "$1" ;;
  due) cmd_due ;;
  permissions|agents) each "$cmd" ;;
  *) usage ;;
esac
