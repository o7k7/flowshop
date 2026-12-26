#!/usr/bin/env bash
# What an existing project already has, for /flow:adopt (flow adopt detect). Read-only: changes nothing.
# Prints: stacks found (and whether their flow plugins are available), docs, commands that could serve as
# verify steps (Makefile targets, package.json scripts), CI workflows, GitHub issues, flow files present.
set -uo pipefail

SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT="${FLOW_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
cd "$ROOT"
have() { command -v "$1" >/dev/null 2>&1; }
plugin() { if have "flow-stack-$1"; then echo "flow-$1 plugin enabled"; else echo "no flow-$1 plugin in this session"; fi; }
first() { find . -path ./node_modules -prune -o -path ./.git -prune -o -name "$1" -print 2>/dev/null | sort | head -n1; }

[[ ${1:-detect} == detect ]] || { echo "Usage: flow adopt detect" >&2; exit 1; }

echo "# Project"
echo "- folder: $ROOT"
echo "- git: $(git remote get-url origin 2>/dev/null || echo 'no remote'), branch $(git branch --show-current 2>/dev/null), $(git rev-list --count HEAD 2>/dev/null || echo 0) commits, last $(git log -1 --format=%cs 2>/dev/null)"
[[ -f .flow/config ]] && echo "- flow: already set up (.flow/config: $(grep -E '^(type|stacks?)=' .flow/config | paste -sd' ' -))"

echo
echo "# Stacks found"
found=0
if [[ -f pubspec.yaml ]] && grep -q 'flutter' pubspec.yaml; then
  echo "- flutter: pubspec.yaml ($(find lib -name '*.dart' 2>/dev/null | wc -l | tr -d ' ') Dart files in lib/, $(find test -name '*_test.dart' 2>/dev/null | wc -l | tr -d ' ') tests) - $(plugin flutter)"
  found=1
fi
if [[ -f package.json ]]; then
  deps=$(python3 -I -c 'import json,sys; d=json.load(open("package.json")); print(" ".join(sorted({**d.get("dependencies",{}), **d.get("devDependencies",{})})))' 2>/dev/null)
  kind=$(printf '%s\n' $deps | grep -E '^(three|phaser|pixi\.js|babylonjs|@babylonjs/core|react|vue|svelte|vite|next|@capacitor/core|playwright|playwright-core)$' | paste -sd' ' -)
  echo "- web: package.json (${kind:-no known framework}) - $(plugin web)"
  found=1
fi
if [[ -n $(first 'capacitor.config.*') ]]; then echo "- capacitor: $(first 'capacitor.config.*' | sed 's|^\./||') (app shell for the web build)"; fi
if [[ -f supabase/config.toml ]]; then
  echo "- supabase: supabase/ ($(ls supabase/migrations 2>/dev/null | wc -l | tr -d ' ') migrations, $(find supabase/functions -mindepth 1 -maxdepth 1 -type d -not -name '_*' 2>/dev/null | wc -l | tr -d ' ') edge functions, $(ls supabase/tests 2>/dev/null | wc -l | tr -d ' ') test files) - $(plugin supabase)"
  found=1
fi
((found)) || echo "- none recognised (flow still works: verify steps can be the project's own commands)"

echo
echo "# Docs"
for f in README.md CLAUDE.md AGENTS.md CONTRIBUTING.md TODO.md ROADMAP.md CHANGELOG.md DESIGN.md GAME_LOGIC.md SETUP.md; do
  [[ -f $f ]] && echo "- $f ($(wc -l <"$f" | tr -d ' ') lines)"
done
[[ -d docs ]] && echo "- docs/: $(find docs -name '*.md' | wc -l | tr -d ' ') Markdown files ($(find docs -name '*.md' | head -n 8 | xargs -n1 basename | paste -sd, - | sed 's/,/, /g'))"
[[ -f TODO.md ]] && echo "  TODO.md: $(grep -cE '^\s*([-*]|[0-9]+\.)\s' TODO.md) list items, $(grep -cE '^\s*[-*] \[ \]' TODO.md) open checkboxes"
[[ -f .claude/settings.json ]] && echo "- .claude/settings.json (hooks: $(grep -c '"hooks"' .claude/settings.json | sed 's/^0$/none/; s/^[1-9].*/yes/'))"

echo
echo "# Commands that could be verify steps"
if [[ -f Makefile ]]; then
  echo "Makefile targets:"
  grep -E '^[A-Za-z0-9_.-]+:([^=]|$)' Makefile | grep -vE '^\.PHONY' | sed -E 's/^([A-Za-z0-9_.-]+):[^#]*(## *(.*))?$/  \1  \3/' | head -n 60
fi
if [[ -f package.json ]]; then
  echo "package.json scripts:"
  python3 -I -c 'import json; [print(f"  {k}: {v}") for k, v in json.load(open("package.json")).get("scripts", {}).items()]' 2>/dev/null | cut -c1-140
fi

echo
echo "# CI"
ls .github/workflows/*.y*ml 2>/dev/null | sed 's/^/- /' || true
[[ -d .github/workflows ]] || echo "- none"

echo
echo "# GitHub issues"
if have gh && gh repo view >/dev/null 2>&1; then
  gh issue list --state open --limit 500 --json number,labels --jq \
    '"- \(length) open, \(map(select([.labels[].name] | any(startswith("status:")) | not)) | length) without a flow status label"' 2>/dev/null
else
  echo "- no GitHub repo reachable with gh"
fi

if have flow-stack-supabase && [[ -f supabase/config.toml ]]; then
  echo
  echo "# Commands that change production (the Supabase guard will block them for Claude)"
  flow-stack-supabase guard-scan "$ROOT" | sed 's/\t/  -- /; s/^/- /'
fi
