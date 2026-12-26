#!/usr/bin/env bash
# SessionStart hook: the stack's rules and the short setup check, only in a project that uses the stack.
STACK_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${CLAUDE_PROJECT_DIR:-$PWD}" 2>/dev/null || exit 0
grep -qE '^stacks?=(.*[ ,])?demo([ ,].*)?$' .flow/config 2>/dev/null || exit 0
echo "# Stack rules (flow-demo)"
echo "flow plugin versions: flow-demo $(bash "$STACK_ROOT/bin/flow-stack-demo" version)"
sed '1d' "$STACK_ROOT/rules/stack.md"
echo
echo "## Setup check (stack)"
out=$(bash "$STACK_ROOT/bin/flow-stack-demo" doctor --quick --brief 2>&1)
if [[ -n $out ]]; then printf '%s\n' "$out"; else echo "all ok"; fi
