#!/usr/bin/env bash
# Runs the project's stack plugins. A project names its stacks in .flow/config, e.g.
#   stacks=web                 or   stacks=flutter supabase
# Each stack plugin ships bin/flow-stack-<name> with the verbs rules, review-paths, doctor, verify, init
# (and loop-allow: the commands flow loop's sessions may run, e.g. Bash(dotnet test:*); generated and regen:
# the files it generates from others, as git pathspecs, and the command that generates them again).
# .flow/config can replace any verify step of one stack with the project's own command:
#   <stack>.<step>=<command>   e.g. flutter.test=make test   web.shots=npm run shots
#
#   flow stack list                         the project's stacks
#   flow stack plugins [names]              those that have a stack plugin (enabled here, or in this marketplace); any
#                                           other name is a stack of the project's own, run by its <stack>.<step>= lines
#   flow stack bundled [names]              those whose plugin is in this marketplace
#   flow stack rules | review-paths | loop-allow   output of every stack
#   flow stack generated                    the files the stacks generate from others (git pathspecs), and the
#                                           project's own (generated=<pathspec> lines in .flow/config)
#   flow stack regen                        generate them again (every stack that lists some)
#   flow stack doctor [--quick] [--brief]   checks of every stack
#   flow stack init                         add every stack's files to the project
#   flow verify <check|data|test|build> [target]
#                                           run the step in every stack, in the listed order
#   flow stack <name> <command> [args]      one stack's own command, e.g. flow stack web setup
# verify exit codes: 0 ok, 1 a step failed (stops there), 3 a step could not run (the others still run).
# verify saves each stack's output to .ticket-drafts/verify-<stack>-<step>.log; when it is not printed to a
# terminal (Claude) and longer than FLOW_VERIFY_LINES (80) lines or FLOW_VERIFY_CHARS (12000) characters, it
# prints a shortened version.
set -uo pipefail

ROOT="${FLOW_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
cd "$ROOT"

usage() {
  awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "${BASH_SOURCE[0]}" >&2
  exit 1
}

# conf <key>: last value of key=... in .flow/config
conf() { sed -n "s/^$1=//p" .flow/config 2>/dev/null | tr -d '\r' | tail -n1; }
VERIFY_LINES="${FLOW_VERIFY_LINES:-80}"
VERIFY_LINES="${VERIFY_LINES//[^0-9]/}"
VERIFY_LINES="${VERIFY_LINES:-80}"
VERIFY_CHARS="${FLOW_VERIFY_CHARS:-12000}"
VERIFY_CHARS="${VERIFY_CHARS//[^0-9]/}"
VERIFY_CHARS="${VERIFY_CHARS:-12000}"

stacks() {
  local s
  s=$(conf stacks)
  [[ -n $s ]] || s=$(conf stack)
  printf '%s\n' $s | tr ',' '\n' | sed '/^$/d'
}

# The stack plugins of this marketplace: one that is not enabled is missing, not a stack of the project's own.
BUNDLED=" supabase flutter web "
have_stack() { command -v "flow-stack-$1" >/dev/null 2>&1; }
own_steps() { grep -qE "^$1\.(check|data|test|build)=." .flow/config 2>/dev/null; }
missing_msg() { # missing_msg <stack> [step]
  if [[ $BUNDLED == *" $1 "* ]]; then echo "the flow-$1 plugin is not enabled: claude plugin install flow-$1@flowshop, then restart claude"
  elif [[ -n ${2:-} ]] && own_steps "$1"; then echo "the project has no command for this step: add $1.$2=<command> to .flow/config ($1.$2=true when there is nothing to run)"
  else echo "the flow-$1 plugin is not enabled; without one, add the project's own commands to .flow/config ($1.check=, $1.test=, $1.build=)"; fi
}

run_stack() { # run_stack <stack> <step> [args]: one stack's verify step (or the project's own command)
  local s="$1" step="$2" override rc
  shift 2
  override=$(conf "$s.$step")
  if [[ -n $override ]]; then
    echo "(project command from .flow/config: $override)"
    bash -c "$override"
    rc=$?
    if (( rc != 0 && rc != 3 )); then rc=1; fi
    return "$rc"
  elif have_stack "$s"; then
    "flow-stack-$s" verify "$step" "$@"
  else
    echo "$s: cannot run: $(missing_msg "$s" "$step")" >&2
    return 3
  fi
}

# show_log <file>: a short log as it is; a long one shortened to the step headers, screenshot lines, the
# first error-looking lines and the end, with the path of the full log. Test and build output can run to
# thousands of lines, and every character Claude reads counts against the plan's usage limit: lines are cut
# at 300 characters, a line a progress bar rewrote with \r shows only its last state, and the whole stays
# within FLOW_VERIFY_CHARS (its first and last halves when the kept lines are still too long).
show_log() {
  local f="$1" n c
  n=$(wc -l <"$f" | tr -d ' ')
  c=$(wc -c <"$f" | tr -d ' ')
  if (( n <= VERIFY_LINES && c <= VERIFY_CHARS )); then cat "$f"; return 0; fi
  awk -v n="$n" -v long=$((n > VERIFY_LINES)) -v tail=40 -v maxerr=30 -v width=300 -v budget="$VERIFY_CHARS" '
    function cut(s) { return length(s) > width ? substr(s, 1, width) " [... " (length(s) - width) " more characters]" : s }
    {
      sub(/\r$/, ""); sub(/.*\r/, "")
      keep = !long
      if (NR > n - tail || /^(==|###) / || /^FLAKY: / || /\.png/ || /[Ss]creenshot/) keep = 1
      low = tolower($0)
      # Error-looking, but not a count of none ("0 errors", "Failed: 0").
      if (!keep && errs < maxerr && low ~ /error|fail|exception|assert|panic|expected|not ok/ &&
          low !~ /(^|[^0-9])0 (error|fail|warning)/ && low !~ /(error|fail)[a-z]*:? *0([^0-9]|$)/) { keep = 1; errs++ }
      if (!keep) { gap++; next }
      if (gap) out[++k] = "  [... " gap " lines ...]"
      gap = 0
      out[++k] = cut($0)
    }
    END {
      if (gap) out[++k] = "  [... " gap " lines ...]"
      for (i = 1; i <= k; i++) total += length(out[i]) + 1
      if (total <= budget) { for (i = 1; i <= k; i++) print out[i]; exit }
      for (i = 1; i <= k && used + length(out[i]) + 1 <= budget / 2; i++) { print out[i]; used += length(out[i]) + 1 }
      from = i; used = 0
      for (j = k; j >= from && used + length(out[j]) + 1 <= budget / 2; j--) used += length(out[j]) + 1
      if (j >= from) print "  [... " (j - from + 1) " more kept lines ...]"
      for (i = j + 1; i <= k; i++) print out[i]
    }' "$f"
  echo "(shortened from $n lines, $c characters: the full output is in $f; grep it for details rather than reading it whole)"
}

cmd_verify() {
  local step="${1:-}" s rc worst=0 any=0 log
  [[ -n $step ]] || { echo "Usage: flow verify check|data|test|build [target]" >&2; exit 1; }
  shift
  for s in "$step" "$@"; do
    if [[ $s =~ ^--?[A-Za-z] ]]; then
      echo "Unknown option: $s. Usage: flow verify check|data|test|build [target]" >&2
      exit 1
    fi
  done
  # What the extension plugins keep current for the code and its tests.
  bash "$(dirname "${BASH_SOURCE[0]}")/ext.sh" before-verify "$step"; rc=$?
  case $rc in
    0) ;;
    3) worst=3 ;;
    *) echo; echo "verify $step FAILED before the stacks ran (see above)"; exit 1 ;;
  esac
  for s in $(stacks); do
    any=1
    echo
    echo "### $s: verify $step"
    case $step in
      check|data|test|build)
        # On a terminal the output streams as before (and is saved); for Claude it is saved, then shortened.
        mkdir -p .ticket-drafts
        log=".ticket-drafts/verify-$s-$step.log"
        if [[ -t 1 ]]; then
          run_stack "$s" "$step" "$@" 2>&1 | tee "$log"
          rc=${PIPESTATUS[0]}
        else
          run_stack "$s" "$step" "$@" >"$log" 2>&1
          rc=$?
          show_log "$log"
        fi ;;
      *) # a stack's own verify command (e.g. flutter run): output as it comes
        run_stack "$s" "$step" "$@"
        rc=$? ;;
    esac
    case $rc in
      0) ;;
      3) worst=3; echo "$s: verify $step could not run (see above); continuing with the other stacks" ;;
      *) echo; echo "verify $step FAILED in stack $s"; exit 1 ;;
    esac
  done
  (( any )) || { echo "No stacks in .flow/config (stacks=...)." >&2; exit 3; }
  echo
  if (( worst == 3 )); then echo "verify $step: some steps could not run"; else echo "verify $step: OK"; fi
  exit "$worst"
}

cmd_plugins() {
  local s
  [[ $# -gt 0 ]] || set -- $(stacks)
  for s in "$@"; do
    if have_stack "$s" || [[ $BUNDLED == *" $s "* ]]; then echo "$s"; fi
  done
}

cmd_bundled() {
  local s
  [[ $# -gt 0 ]] || set -- $(stacks)
  for s in "$@"; do
    if [[ $BUNDLED == *" $s "* ]]; then echo "$s"; fi
  done
}

cmd_each() { # cmd_each <verb> [args]: run a verb in every stack
  local verb="$1" s
  shift
  for s in $(stacks); do
    if have_stack "$s"; then
      "flow-stack-$s" "$verb" "$@"
    elif [[ $verb == doctor && -z $(cmd_plugins "$s") ]]; then
      if ! own_steps "$s"; then
        printf '  FAIL  %s\n        -> %s\n' "stack $s has no plugin and no commands: flow verify has nothing to run" \
          "add the project's own to .flow/config, e.g. $s.check=make lint, $s.test=make test, $s.build=make build"
      elif [[ " $* " != *" --brief "* ]]; then
        printf '  ok    %s\n' "stack $s: the project's own commands ($s.* in .flow/config)"
      fi
    elif [[ $verb == doctor ]] && grep -qE "^$s\.(check|data|test|build)=" .flow/config 2>/dev/null; then
      printf '  warn  %s\n        -> %s\n' "no flow-$s plugin: verify uses the project's own commands ($s.* in .flow/config)" \
        "for the rest of the stack: claude plugin install flow-$s@flowshop, then restart claude"
    elif [[ $verb == doctor ]]; then
      printf '  FAIL  %s\n        -> %s\n' "flow-$s plugin not enabled" "claude plugin install flow-$s@flowshop, then restart claude"
    elif [[ $verb != review-paths && $verb != loop-allow && -n $(cmd_plugins "$s") ]]; then
      echo "($s: $(missing_msg "$s"))" >&2
    fi
  done
}

# The stacks' generated files as git pathspecs. A stack without the verb (an older plugin) prints its usage:
# only path-like lines inside the project are kept, so it lists none.
stack_generated() {
  "flow-stack-$1" generated 2>/dev/null | tr -d '\r' | grep -E '^[A-Za-z0-9._][A-Za-z0-9._/*-]*$' | grep -vE '(^|/)\.\.?(/|$)'
}
cmd_generated() {
  local s
  {
    for s in $(stacks); do
      if have_stack "$s"; then stack_generated "$s" || true; fi
    done
    # The project's own (generated= lines in .flow/config): files its build writes, e.g. assets a scene builder makes.
    sed -n 's/^generated=//p' .flow/config 2>/dev/null | tr -d '\r' |
      grep -E '^[A-Za-z0-9._][A-Za-z0-9._/*-]*$' | grep -vE '(^|/)\.\.?(/|$)' || true
  } | awk '!seen[$0]++'
}
cmd_regen() { # every stack that lists generated files generates them again; 1 when one of them fails
  local s rc=0
  for s in $(stacks); do
    if have_stack "$s" && [[ -n $(stack_generated "$s") ]]; then "flow-stack-$s" regen || rc=1; fi
  done
  return "$rc"
}

cmd="${1:-}"
shift || true
# -h / --help anywhere: usage only, nothing run. A stack's own command asks that stack for its usage.
for a in "$cmd" "$@"; do
  case "$a" in -h|--help)
    case "$cmd" in
      ""|-h|--help|help|list|plugins|bundled|verify|review-paths|loop-allow|generated|regen|rules|doctor|init) ;;
      *) if have_stack "$cmd"; then exec "flow-stack-$cmd" "$@"; fi ;;
    esac
    (usage) 2>&1 || true
    exit 0 ;;
  esac
done
case "$cmd" in
  list) stacks ;;
  plugins) cmd_plugins "$@" ;;
  bundled) cmd_bundled "$@" ;;
  verify) cmd_verify "$@" ;;
  review-paths) cmd_each review-paths | awk '!seen[$0]++' ;;
  # A stack without the verb (an older plugin) prints its usage: only permission rules are kept.
  loop-allow) { cmd_each loop-allow 2>/dev/null || true; } | tr -d '\r' | grep -E '^[A-Z][A-Za-z]*(\(.+\))?$' | awk '!seen[$0]++'
    exit 0 ;;
  generated) cmd_generated; exit 0 ;;
  regen) cmd_regen; exit $? ;;
  rules|doctor|init) cmd_each "$cmd" "$@" ;;
  ""|-h|--help|help) usage ;;
  *)
    if have_stack "$cmd"; then exec "flow-stack-$cmd" "$@"; fi
    echo "Unknown stack or command '$cmd'. $(missing_msg "$cmd")" >&2
    exit 3 ;;
esac
