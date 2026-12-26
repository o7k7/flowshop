#!/usr/bin/env bash
# Adds the web stack to a flow project (flow stack init / flow init --stack web). Never overwrites.
# Adds tests/flow/browser.mjs (Chromium on any OS, screenshots); a new project also gets a package.json.
set -euo pipefail

SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT="${FLOW_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
cd "$ROOT"
APP=$(sed -n 's/^web\.project=//p' .flow/config 2>/dev/null | tr -d '\r' | tail -n1)
APP="${APP:-.}"

if [[ ${1:-} != --setup && ! -f $APP/package.json ]]; then
  mkdir -p "$APP"
  name=$(basename "$(cd "$APP" && pwd)" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9-\n' '-')
  printf '{\n  "name": "%s",\n  "private": true,\n  "type": "module",\n  "scripts": {\n    "test": "node --test"\n  }\n}\n' "$name" >"$APP/package.json"
  echo "  seed   $APP/package.json"
fi
if [[ -f $APP/tests/flow/browser.mjs ]]; then
  echo "  keep   $APP/tests/flow/browser.mjs"
else
  mkdir -p "$APP/tests/flow"
  cp "$SELF/templates/tests/flow/browser.mjs" "$APP/tests/flow/browser.mjs"
  echo "  seed   $APP/tests/flow/browser.mjs (Chromium on any OS, screenshots)"
fi
[[ ${1:-} == --setup ]] && exit 0

touch .gitignore
for line in "node_modules/" "test-output/" "dist/"; do
  grep -qxF -- "$line" .gitignore || echo "$line" >>.gitignore
done
[[ ! -f .flow/config ]] || grep -q '^min\.flow-web=' .flow/config ||
  echo "min.flow-web=$(sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$SELF/.claude-plugin/plugin.json")" >>.flow/config
if [[ -f ONBOARDING.md ]] && ! grep -q '^## Stack: web' ONBOARDING.md; then
  cat >>ONBOARDING.md <<'MD'

## Stack: web
1. Install Node.js LTS. For UI tests and screenshots: `npx playwright install chromium-headless-shell`.
2. Capacitor app builds: Android Studio (its JDK and Android SDK); iOS needs a Mac with Xcode.
3. In claude: `/flow:doctor`, then `flow verify test`.
MD
  echo "  added  ONBOARDING.md section \"Stack: web\""
fi
