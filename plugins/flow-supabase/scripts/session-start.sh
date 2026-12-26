#!/usr/bin/env bash
# SessionStart hook of flow-supabase: stack rules plus the stack part of the setup check (< 10,000 chars).
STACK_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${CLAUDE_PROJECT_DIR:-$PWD}" 2>/dev/null || exit 0
grep -qE '^stacks?=(.*[ ,])?supabase([ ,].*)?$' .flow/config 2>/dev/null || exit 0
echo "# Stack rules (flow-supabase)"
echo "flow plugin versions: flow-supabase $(sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$STACK_ROOT/.claude-plugin/plugin.json")"
echo
sed '1d' "$STACK_ROOT/rules/stack.md"
echo
echo "## Setup check (stack)"
out=$(bash "$STACK_ROOT/scripts/doctor.sh" --quick --brief 2>&1)
if [[ -n $out ]]; then printf '%s\n' "$out"; else echo "all ok"; fi
