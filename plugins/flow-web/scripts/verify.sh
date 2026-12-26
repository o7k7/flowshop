#!/usr/bin/env bash
# flow verify for the web stack (JavaScript/TypeScript, e.g. a Three.js game), with an optional Capacitor
# app shell. The project folder: web.project= in .flow/config, else the repo root.
#   check            dependencies installed; npm run lint / typecheck when the project has them; TypeScript
#                    (tsc --noEmit) when there is a tsconfig.json; else node --check of every JS module
#   data             copy shared-specs/data/*.json into web.data_dir (when set), then npm test
#   test             npm test, then the UI tests (web.ui=<command>, else the scripts test:ui, test:e2e,
#                    test:play, shots that exist); lists the screenshots in test-output/screenshots/ and in the
#                    project's own folders (web.screenshots=<dir> ...) written by this run
#   build [target]   web (default): npm run build when the project has it; android: web build, npx cap sync
#                    android, Gradle debug APK; ios: web build and npx cap sync ios (Xcode does the rest)
#   capacitor        add a Capacitor shell: capacitor.config.json (web.app_id, web.dist) and the next steps
# Exit codes: 0 ok, 1 failed, 3 cannot run (see the message).
set -uo pipefail

ROOT="${FLOW_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
cd "$ROOT"
conf() { sed -n "s/^$1=//p" .flow/config 2>/dev/null | tr -d '\r' | tail -n1; }
APP=$(conf web.project)
APP="${APP:-.}"
step() { echo; echo "== $*"; }
have() { command -v "$1" >/dev/null 2>&1; }

need() {
  have node && have npm || { echo "Node.js missing: install Node.js LTS (https://nodejs.org)." >&2; exit 3; }
  [[ -f $APP/package.json ]] || { echo "No package.json in $APP/ (set web.project=<folder> in .flow/config)." >&2; exit 3; }
  cd "$APP"
  if [[ ! -d node_modules ]] && node -e 'const p=require("./package.json");process.exit(Object.keys({...p.dependencies,...p.devDependencies}).length?0:1)' 2>/dev/null; then
    step "install dependencies"
    if [[ -f package-lock.json ]]; then npm ci --no-audit --no-fund || exit 1; else npm install --no-audit --no-fund || exit 1; fi
  fi
}
has_script() { node -e 'process.exit(require("./package.json").scripts?.[process.argv[1]] ? 0 : 1)' "$1" 2>/dev/null; }
capacitor_config() { ls capacitor.config.json capacitor.config.ts capacitor.config.js 2>/dev/null | head -n1; }
web_dist() { node -e 'try{const c=require("./capacitor.config.json");console.log(c.webDir||"")}catch{}' 2>/dev/null; }

java_home() {
  local j
  [[ -n ${JAVA_HOME:-} ]] && { echo "$JAVA_HOME"; return 0; }
  for j in /opt/android-studio/jbr "$HOME/android-studio/jbr" /snap/android-studio/current/jbr \
    "/Applications/Android Studio.app/Contents/jbr/Contents/Home"; do
    [[ -x $j/bin/java ]] && { echo "$j"; return 0; }
  done
  have java && { dirname "$(dirname "$(readlink -f "$(command -v java)")")"; return 0; }
  return 1
}

check_js() {
  local files n=0 f
  files=$(find . -type f \( -name '*.js' -o -name '*.mjs' \) -not -path './node_modules/*' -not -path './dist/*' \
    -not -path './build/*' -not -path './android/*' -not -path './ios/*' -not -path './test-output/*' -not -name '*.min.js' | sort)
  for f in $files; do
    node --check "$f" 2>&1 || { echo "syntax error: $f"; n=$((n + 1)); }
  done
  echo "node --check: $(printf '%s\n' $files | grep -c .) files, $n with errors"
  ((n == 0))
}

mode="${1:-}"
shift || true
case "$mode" in
  check)
    need
    ran=0
    for s in lint typecheck; do
      if has_script "$s"; then step "npm run $s"; npm run -s "$s" || exit 1; ran=1; fi
    done
    if [[ -f tsconfig.json && -x node_modules/.bin/tsc ]]; then
      step "tsc --noEmit"; node_modules/.bin/tsc --noEmit || exit 1
    elif ((ran == 0)); then
      step "syntax check of every JS module (node --check)"; check_js || exit 1
    fi ;;
  data)
    need
    dir=$(conf web.data_dir)
    if [[ -n $dir && -d ${ROOT}/shared-specs/data ]]; then
      mkdir -p "$dir"
      for f in "$ROOT"/shared-specs/data/*.json; do [[ $f == *.schema.json ]] || cp "$f" "$dir/"; done
      echo "copied the game data to $dir/"
    fi
    if has_script test; then step "npm test"; npm test || exit 1; else echo "(no test script)"; fi ;;
  test)
    need
    rm -rf test-output/screenshots
    stamp=$(mktemp)
    trap 'rm -f "$stamp"' EXIT
    if has_script test; then step "npm test"; npm test || exit 1; else echo "(no npm test script)"; fi
    ui=$(cd "$ROOT" && conf web.ui)
    if [[ -n $ui ]]; then
      step "UI tests: $ui"; bash -c "$ui" || exit 1
    else
      for s in test:ui test:e2e test:play shots; do
        if has_script "$s"; then step "npm run $s"; npm run -s "$s" || exit 1; fi
      done
    fi
    shots=""
    for d in test-output/screenshots $(cd "$ROOT" && conf web.screenshots); do
      [[ -d $d ]] && shots="$shots$(find "$d" -name '*.png' -newer "$stamp" 2>/dev/null)"$'\n'
    done
    if [[ -n ${shots//[[:space:]]/} ]]; then
      printf '%s\n' "$shots" | sed '/^$/d; s|^\./||' | sort -u | sed 's/^/screenshot: /'
      echo "Open the screenshots of your ticket (<N>-...) and compare them with its acceptance criteria."
    fi ;;
  build)
    need
    target="${1:-web}"
    if has_script build; then step "npm run build"; npm run -s build || exit 1
    elif [[ $target == web ]]; then echo "(no build script: the project is served as it is)"; fi
    [[ $target == web ]] && exit 0
    [[ -n $(capacitor_config) ]] || { echo "No Capacitor config: flow stack web capacitor sets one up." >&2; exit 1; }
    [[ -x node_modules/.bin/cap ]] || { echo "Capacitor CLI missing: npm i -D @capacitor/cli @capacitor/core @capacitor/$target" >&2; exit 3; }
    dist=$(web_dist)
    [[ -z $dist || -f $dist/index.html ]] || { echo "webDir $dist/ has no index.html: the web build must produce it." >&2; exit 1; }
    [[ -d $target ]] || { step "npx cap add $target"; node_modules/.bin/cap add "$target" || exit 1; }
    step "npx cap sync $target"
    node_modules/.bin/cap sync "$target" || exit 1
    if [[ $target == android ]]; then
      jh=$(java_home) || { echo "No Java for Gradle: install Android Studio (its JDK) or set JAVA_HOME." >&2; exit 3; }
      export JAVA_HOME="$jh"
      export ANDROID_HOME="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Android/Sdk}}"
      [[ -d $ANDROID_HOME/platforms || -d $HOME/Library/Android/sdk/platforms ]] || { echo "Android SDK not found: install Android Studio or set ANDROID_HOME." >&2; exit 3; }
      step "Gradle assembleDebug"
      (cd android && ./gradlew -q assembleDebug) || exit 1
      find android/app/build/outputs/apk -name '*.apk' | sed 's/^/build: /'
    else
      echo "iOS: open ios/App/App.xcworkspace in Xcode to build and sign (macOS only)."
    fi ;;
  capacitor)
    [[ -f $APP/package.json ]] || { echo "No package.json in $APP/." >&2; exit 1; }
    cd "$APP"
    if [[ -n $(capacitor_config) ]]; then echo "  keep   $(capacitor_config)"; exit 0; fi
    name=$(node -e 'console.log(require("./package.json").name||"app")')
    app_id=$(cd "$ROOT" && conf web.app_id)
    dist=$(cd "$ROOT" && conf web.dist)
    node -e 'const [id,name,dir]=process.argv.slice(1);require("fs").writeFileSync("capacitor.config.json",JSON.stringify({appId:id,appName:name,webDir:dir},null,2)+"\n")' \
      "${app_id:-dev.flow.$(printf '%s' "$name" | tr -cd 'a-z0-9')}" "$name" "${dist:-dist}"
    echo "  seed   capacitor.config.json (appId ${app_id:-dev.flow.$(printf '%s' "$name" | tr -cd 'a-z0-9')}, webDir ${dist:-dist})"
    echo "Next: npm i @capacitor/core && npm i -D @capacitor/cli @capacitor/android; the web build must write"
    echo "${dist:-dist}/index.html; then flow verify build android. Set web.app_id= first for the real app id." ;;
  *) echo "Usage: flow verify check|data|test|build [web|android|ios]" >&2; exit 1 ;;
esac
