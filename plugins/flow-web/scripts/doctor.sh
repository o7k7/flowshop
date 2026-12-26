#!/usr/bin/env bash
# Stack part of the setup check for web projects: Node, project, browser for UI tests, Capacitor tools.
# Same output format as flow doctor. Usage: flow stack doctor [--quick] [--brief]
set -uo pipefail

BRIEFM=0
for a in "$@"; do [[ $a == --brief ]] && BRIEFM=1; done
ROOT="${FLOW_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
ok() { [[ $BRIEFM -eq 1 ]] || printf '  ok    %s\n' "$1"; }
fail() { printf '  FAIL  %s\n        -> %s\n' "$1" "$2"; }
warn() { printf '  warn  %s\n        -> %s\n' "$1" "$2"; }
section() { [[ $BRIEFM -eq 1 ]] || echo "$1"; }
have() { command -v "$1" >/dev/null 2>&1; }
conf() { sed -n "s/^$1=//p" .flow/config 2>/dev/null | tr -d '\r' | tail -n1; }
APP=$(conf web.project)
APP="${APP:-.}"

section "Stack: web"
version=$(sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$SELF/.claude-plugin/plugin.json")
min=$(conf min.flow-web)
if [[ -n $min ]] && awk -v a="$version" -v b="$min" 'BEGIN { n = split(a, x, "."); m = split(b, y, "."); if (m > n) n = m
    for (i = 1; i <= n; i++) { if (x[i] + 0 < y[i] + 0) exit 0; if (x[i] + 0 > y[i] + 0) exit 1 } exit 1 }'; then
  fail "flow-web plugin $version is older than this project needs ($min)" \
    "claude plugin marketplace update flowshop && claude plugin update flow-web@flowshop, then restart claude"
else
  ok "flow-web plugin $version${min:+ (project needs $min)}"
fi
if have node; then ok "Node.js $(node --version)"; else fail "Node.js missing" "install Node.js LTS (https://nodejs.org)"; fi
if [[ ! -f $APP/package.json ]]; then
  warn "no package.json in $APP/" "new project: npm init -y; project in a subfolder: web.project=<folder> in .flow/config"
  exit 0
fi
ok "web project $APP/ ($(cd "$APP" && node -e 'console.log(require("./package.json").name||"")' 2>/dev/null))"
if [[ -f $APP/tests/flow/browser.mjs ]]; then
  chromium=$(cd "$APP" && node -e 'import("./tests/flow/browser.mjs").then(m=>console.log(m.findChromium()||""))' 2>/dev/null)
  if [[ -n $chromium ]]; then ok "Chromium for UI tests: $chromium"
  else warn "no Chromium for UI tests and screenshots" "npx playwright install chromium-headless-shell (or set CHROMIUM_PATH)"; fi
else
  warn "browser helper missing (UI tests cannot find Chromium on every OS)" "flow stack web setup"
fi
cap=$(cd "$APP" && ls capacitor.config.json capacitor.config.ts capacitor.config.js 2>/dev/null | head -n1)
if [[ -n $cap ]]; then
  ok "Capacitor app shell ($cap)"
  [[ -x $APP/node_modules/.bin/cap ]] || warn "Capacitor CLI not installed" "npm i -D @capacitor/cli @capacitor/core @capacitor/android"
  jbr=""
  for j in "${JAVA_HOME:-}" /opt/android-studio/jbr "$HOME/android-studio/jbr" "/Applications/Android Studio.app/Contents/jbr/Contents/Home"; do
    [[ -n $j && -x $j/bin/java ]] && { jbr=$j; break; }
  done
  if [[ -n $jbr ]] || have java; then ok "Java for Android builds"; else warn "no Java for Android builds" "install Android Studio (its JDK) or set JAVA_HOME"; fi
fi
