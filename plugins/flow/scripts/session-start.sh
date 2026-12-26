#!/usr/bin/env bash
# SessionStart hook (also after /clear and compaction): puts the workflow rules and the core setup
# check into Claude's context. Claude Code caps hook output at 10,000 characters, so keep it short.
FLOW_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${CLAUDE_PROJECT_DIR:-$PWD}" 2>/dev/null || exit 0
if [[ ! -f .flow/config ]]; then
  echo "flow plugin: this folder is not set up for the flow workflow (no .flow/config). The lead runs /flow:init to set it up."
  exit 0
fi
sed "s|\${FLOW_ROOT}|$FLOW_ROOT|g" "$FLOW_ROOT/rules/core.md"
# One line flow usage reads back from the transcript, to tell sessions of different plugin versions apart.
echo
echo "flow plugin versions: flow $(sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$FLOW_ROOT/.claude-plugin/plugin.json")"
stacks=$(bash "$FLOW_ROOT/scripts/stack.sh" list | tr '\n' ' ')
if [[ -n ${stacks// /} ]]; then
  echo
  echo "Stacks of this project: $stacks. Each stack plugin adds a section \"Stack rules (flow-<stack>)\"; if one is missing, that plugin is not enabled: tell the dev to run /flow:doctor."
fi
exts=$(bash "$FLOW_ROOT/scripts/ext.sh" list | paste -sd' ' -)
if [[ -n $exts ]]; then
  echo
  echo "Extensions of this project: $exts. Each extension plugin adds a section \"Extension rules (flow-<name>)\"; if one is missing, that plugin is not enabled: tell the dev to run /flow:doctor."
fi
echo
echo "## Setup check (core)"
PATH="$FLOW_ROOT/bin:$PATH" FLOW_SKIP_STACK=1 bash "$FLOW_ROOT/scripts/doctor.sh" --quick --brief
