#!/usr/bin/env bash
# Stack part of the setup check for Flutter: SDK and version, project, screenshot helper, Android build tools.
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
conf() { sed -n "s/^$1=//p" .flow/config 2>/dev/null | tr -d '\r' | tail -n1; }
APP=$(conf flutter.project)
APP="${APP:-.}"

section "Stack: Flutter"
version=$(sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$SELF/.claude-plugin/plugin.json")
min=$(conf min.flow-flutter)
if [[ -n $min ]] && awk -v a="$version" -v b="$min" 'BEGIN { n = split(a, x, "."); m = split(b, y, "."); if (m > n) n = m
    for (i = 1; i <= n; i++) { if (x[i] + 0 < y[i] + 0) exit 0; if (x[i] + 0 > y[i] + 0) exit 1 } exit 1 }'; then
  fail "flow-flutter plugin $version is older than this project needs ($min)" \
    "claude plugin marketplace update flowshop && claude plugin update flow-flutter@flowshop, then restart claude"
else
  ok "flow-flutter plugin $version${min:+ (project needs $min)}"
fi

if flutter=$(bash "$SELF/scripts/verify.sh" raw --version --machine 2>/dev/null | python3 -I -c \
  'import json,sys; d=json.load(sys.stdin); print(d["frameworkVersion"], "(Dart", d["dartSdkVersion"] + ")")' 2>/dev/null); then
  ok "Flutter $flutter"
  # minimum versions from pubspec.yaml (environment: flutter: ">=x.y.z", sdk: ">=a.b.c")
  have_fl=${flutter%% *}
  have_dart=$(printf '%s' "$flutter" | sed -n 's/.*(Dart \([0-9.]*\).*/\1/p')
  need_fl=$(sed -n '/^environment:/,/^[^[:space:]]/p' "$APP/pubspec.yaml" 2>/dev/null | sed -n 's/^[[:space:]]*flutter:[^0-9]*>=[[:space:]]*\([0-9.]*\).*/\1/p' | head -n1)
  need_dart=$(sed -n '/^environment:/,/^[^[:space:]]/p' "$APP/pubspec.yaml" 2>/dev/null | sed -n 's/^[[:space:]]*sdk:[^0-9]*>=[[:space:]]*\([0-9.]*\).*/\1/p' | head -n1)
  older() { awk -v a="$1" -v b="$2" 'BEGIN { n = split(a, x, "."); m = split(b, y, "."); if (m > n) n = m
    for (i = 1; i <= n; i++) { if (x[i] + 0 < y[i] + 0) exit 0; if (x[i] + 0 > y[i] + 0) exit 1 } exit 1 }'; }
  if [[ -n $need_fl ]] && older "$have_fl" "$need_fl"; then
    fail "the project needs Flutter $need_fl or newer (installed: $have_fl)" "flutter upgrade (or install $need_fl)"
  elif [[ -n $need_dart && -n $have_dart ]] && older "$have_dart" "$need_dart"; then
    fail "the project needs Dart $need_dart or newer (installed: $have_dart)" "flutter upgrade"
  fi
  pin=$(cat "$APP/.flutter-version" 2>/dev/null || sed -n 's/.*"flutter": *"\([^"]*\)".*/\1/p' "$APP/.fvmrc" 2>/dev/null)
  if [[ -n $pin && $flutter != "$pin"* ]]; then warn "the project pins Flutter $pin" "install that version (fvm install $pin) or update the pin"; fi
elif [[ -f $APP/pubspec.yaml ]]; then
  fail "Flutter not found" "install Flutter (https://docs.flutter.dev/get-started/install) or put it on PATH"
fi

if [[ ! -f $APP/pubspec.yaml ]]; then
  warn "no pubspec.yaml in $APP/" "new app: flow stack init (flutter create); app in a subfolder: flutter.project=<folder> in .flow/config"
  exit 0
fi
ok "Flutter project $APP/ ($(sed -n 's/^name: *//p' "$APP/pubspec.yaml" | head -n1))"
if [[ -f $APP/test/flow/screenshot.dart ]]; then ok "screenshot helper (test/flow/screenshot.dart)"
else warn "screenshot helper missing (widget tests cannot save screenshots)" "flow stack flutter setup"; fi
sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Android/Sdk}}"
if [[ -d $APP/android ]]; then
  if [[ -d $sdk/platforms || -d $HOME/Library/Android/sdk/platforms ]]; then ok "Android SDK"
  else warn "Android SDK not found (only builds need it)" "install Android Studio, or set ANDROID_HOME"; fi
fi
