#!/usr/bin/env bash
# flow verify for the Flutter stack (the app folder: flutter.project= in .flow/config, else the repo root):
# Before check, data and test: code generation the project needs (flutter gen-l10n when there is an
# l10n.yaml; build_runner when generated part files are missing), as a fresh clone has none of it.
# .flow/config: flutter.test_args= (e.g. --dart-define-from-file=env/dev.json), flutter.build_args=.
#   check            flutter analyze, then dart format check of lib/ and test/ (flutter.format=false skips it)
#   data             copy shared-specs/data/*.json into assets/data/ (when the app has that folder), flutter test
#   test             flutter test (unit and widget tests; integration_test needs a device and is not run);
#                    lists the screenshots widget tests saved with test/flow/screenshot.dart
#   build [target]   debug build: apk (default), appbundle, web, ios, linux, macos, windows
#   run <args>       the Flutter binary with any arguments
# Flutter: on PATH, else $FLUTTER_ROOT, ~/development/flutter, ~/flutter, ~/snap/flutter, /opt/flutter, ~/fvm/default.
# Exit codes: 0 ok, 1 failed, 3 cannot run (see the message).
set -uo pipefail

ROOT="${FLOW_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
cd "$ROOT"
conf() { sed -n "s/^$1=//p" .flow/config 2>/dev/null | tr -d '\r' | tail -n1; }
APP=$(conf flutter.project)
APP="${APP:-.}"
step() { echo; echo "== $*"; }

find_flutter() {
  local c
  for c in "$(command -v flutter 2>/dev/null)" "${FLUTTER_ROOT:+$FLUTTER_ROOT/bin/flutter}" \
    "$HOME/development/flutter/bin/flutter" "$HOME/flutter/bin/flutter" "$HOME/snap/flutter/common/flutter/bin/flutter" \
    "/opt/flutter/bin/flutter" "$HOME/fvm/default/bin/flutter"; do
    if [[ -n $c && -x $c ]]; then echo "$c"; return 0; fi
  done
  return 1
}

need_flutter() {
  FLUTTER=$(find_flutter) || {
    echo "Flutter not found: install it (https://docs.flutter.dev/get-started/install) or put it on PATH." >&2
    exit 3
  }
  export PATH="$(dirname "$FLUTTER"):$PATH"
}
need() {
  need_flutter
  [[ -f $APP/pubspec.yaml ]] || { echo "No pubspec.yaml in $APP/ (set flutter.project=<folder> in .flow/config)." >&2; exit 3; }
}

android_ready() {
  local sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Android/Sdk}}"
  [[ -d $sdk/platforms || -d $HOME/Library/Android/sdk/platforms ]] || { echo "Android SDK not found (ANDROID_HOME or ~/Android/Sdk): install Android Studio." >&2; return 1; }
  local j jdk=""
  for j in "${JAVA_HOME:-}" /opt/android-studio/jbr "$HOME/android-studio/jbr" /snap/android-studio/current/jbr \
    "/Applications/Android Studio.app/Contents/jbr/Contents/Home"; do
    [[ -n $j && -x $j/bin/java ]] && jdk=$j && break
  done
  if [[ -z $jdk ]] && ! command -v java >/dev/null 2>&1 && ! "$FLUTTER" config --list 2>/dev/null | grep -q 'jdk-dir: /'; then
    echo "No Java found for Gradle: install Android Studio (its JDK) or set JAVA_HOME." >&2
    return 1
  fi
}

copy_data() {
  local f n=0
  [[ -d shared-specs/data && ( -d $APP/assets/data || -n $(grep -E '^\s*-\s*assets/data/?\s*$' "$APP/pubspec.yaml") ) ]] || return 0
  mkdir -p "$APP/assets/data"
  for f in shared-specs/data/*.json; do
    [[ -f $f && $f != *.schema.json ]] || continue
    cmp -s "$f" "$APP/assets/data/$(basename "$f")" || { cp "$f" "$APP/assets/data/"; n=$((n + 1)); }
  done
  ((n == 0)) || echo "copied $n data file(s) to $APP/assets/data/"
}

generate() {
  if [[ -f $APP/l10n.yaml ]]; then
    (cd "$APP" && "$FLUTTER" gen-l10n >/dev/null) || { echo "flutter gen-l10n failed"; return 1; }
  fi
  if grep -qE '^\s+build_runner:' "$APP/pubspec.yaml"; then
    local missing
    missing=$(cd "$APP" && grep -rhoE "^part '[^']+\.g\.dart'" lib 2>/dev/null | wc -l)
    if ((missing > 0)) && [[ -z $(find "$APP/lib" -name '*.g.dart' | head -n1) ]]; then
      step "build_runner (generated code)"
      (cd "$APP" && "$(dirname "$FLUTTER")/dart" run build_runner build --delete-conflicting-outputs) || return 1
    fi
  fi
}

run_tests() {
  rm -rf "$APP/build/flow_screenshots"
  # shellcheck disable=SC2046
  (cd "$APP" && "$FLUTTER" test --reporter compact $(conf flutter.test_args)) || return 1
  if [[ -d $APP/build/flow_screenshots ]]; then
    find "$APP/build/flow_screenshots" -name '*.png' | sort | sed 's|^\./||; s/^/screenshot: /'
    echo "Open the screenshots of your ticket (<N>-...) and compare them with its acceptance criteria."
  fi
}

mode="${1:-}"
shift || true
case "$mode" in
  check)
    need
    generate || exit 1
    step "flutter analyze"
    (cd "$APP" && "$FLUTTER" analyze) || exit 1
    if [[ $(conf flutter.format) != false ]]; then
      step "dart format (check only)"
      dirs=""
      for d in lib test integration_test; do [[ -d $APP/$d ]] && dirs="$dirs $d"; done
      # shellcheck disable=SC2086
      (cd "$APP" && "$(dirname "$FLUTTER")/dart" format --output=none --set-exit-if-changed $dirs) ||
        { echo "Unformatted files (listed above): run dart format$dirs in $APP/"; exit 1; }
    fi ;;
  data)
    need
    generate || exit 1
    copy_data
    step "flutter test"
    run_tests || exit 1 ;;
  test)
    need
    generate || exit 1
    copy_data
    step "flutter test (unit and widget tests, screenshots)"
    run_tests || exit 1 ;;
  build)
    need
    target="${1:-apk}"
    case "$target" in apk|appbundle) android_ready || exit 3 ;; esac
    step "flutter build $target (debug)"
    generate || exit 1
    args=$(conf flutter.build_args)
    # shellcheck disable=SC2086
    case "$target" in
      web) (cd "$APP" && "$FLUTTER" build web $args) || exit 1 ;;
      ios) (cd "$APP" && "$FLUTTER" build ios --debug --no-codesign $args) || exit 1 ;;
      *) (cd "$APP" && "$FLUTTER" build "$target" --debug $args) || exit 1 ;;
    esac ;;
  run) need; cd "$APP" && exec "$FLUTTER" "$@" ;;
  raw) need_flutter; exec "$FLUTTER" "$@" ;;
  dart) need; cd "$APP" && exec "$(dirname "$FLUTTER")/dart" "$@" ;;  # in the current folder, no project needed (flutter create, --version)
  *) echo "Usage: flow verify check|data|test|build [apk|appbundle|web|ios|linux]" >&2; exit 1 ;;
esac
