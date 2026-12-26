#!/usr/bin/env bash
# Adds the Flutter stack to a flow project (flow stack init / flow init --stack flutter). Never overwrites.
# New project (no pubspec.yaml): flutter create in the app folder, plus a sample screenshot test.
# Existing project, or --setup: only the screenshot helper test/flow/screenshot.dart.
set -euo pipefail

SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT="${FLOW_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
cd "$ROOT"
APP=$(sed -n 's/^flutter\.project=//p' .flow/config 2>/dev/null | tr -d '\r' | tail -n1)
APP="${APP:-.}"

created=0
if [[ ${1:-} != --setup && ! -f $APP/pubspec.yaml ]]; then
  name=$(basename "$(cd "$APP" 2>/dev/null && pwd || echo "$ROOT")" | tr '[:upper:]-' '[:lower:]_' | sed 's/[^a-z0-9_]//g; s/^[0-9_]*//')
  name="${name:-app}"
  mkdir -p "$APP"
  if (cd "$APP" && bash "$SELF/scripts/verify.sh" raw create --org dev.flow --project-name "$name" --platforms android,ios,web . >/dev/null); then
    echo "  seed   Flutter app $name in $APP/ (flutter create)"
    created=1
  else
    echo "  Flutter not found or flutter create failed: install Flutter, then run flow stack init again."
  fi
fi

if [[ -f $APP/pubspec.yaml ]]; then
  if [[ -f $APP/test/flow/screenshot.dart ]]; then
    echo "  keep   $APP/test/flow/screenshot.dart"
  else
    mkdir -p "$APP/test/flow"
    cp "$SELF/templates/test/flow/screenshot.dart" "$APP/test/flow/screenshot.dart"
    # in the project's own format settings (page width, language version from pub get), so its format
    # check stays green
    bash "$SELF/scripts/verify.sh" run pub get >/dev/null 2>&1 || true
    bash "$SELF/scripts/verify.sh" dart format test/flow/screenshot.dart >/dev/null 2>&1 || true
    echo "  seed   $APP/test/flow/screenshot.dart (screenshots from widget tests)"
  fi
  if ((created)) && grep -q 'MyApp' "$APP/lib/main.dart" 2>/dev/null; then
    pkg=$(sed -n 's/^name: *//p' "$APP/pubspec.yaml" | head -n1)
    cat >"$APP/test/flow_sample_screenshot_test.dart" <<DART
// Sample: a widget test that checks the screen and saves screenshots (flow verify test lists them).
import 'package:$pkg/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'flow/screenshot.dart';

void main() {
  testWidgets('counter starts at 0 and goes up', (tester) async {
    phoneSize(tester);
    await tester.pumpWidget(const MyApp());
    expect(find.text('0'), findsOneWidget);
    await screenshot(tester, '0-start');
    await tester.tap(find.byIcon(Icons.add));
    await tester.pump();
    expect(find.text('1'), findsOneWidget);
    await screenshot(tester, '0-after-tap');
  });
}
DART
    echo "  seed   $APP/test/flow_sample_screenshot_test.dart"
  fi
fi

[[ ${1:-} == --setup ]] && exit 0
touch .gitignore
for line in "build/" ".dart_tool/"; do
  b="$line"; [[ $APP == . ]] || b="${APP#./}/$line"
  grep -qxF -- "$b" .gitignore || grep -qxF -- "/$b" .gitignore || echo "$b" >>.gitignore
done
[[ ! -f .flow/config ]] || grep -q '^min\.flow-flutter=' .flow/config ||
  echo "min.flow-flutter=$(sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$SELF/.claude-plugin/plugin.json")" >>.flow/config
if [[ -f ONBOARDING.md ]] && ! grep -q '^## Stack: Flutter' ONBOARDING.md; then
  cat >>ONBOARDING.md <<'MD'

## Stack: Flutter
1. Install Flutter (https://docs.flutter.dev/get-started/install); for Android builds also Android Studio.
2. In claude: `/flow:doctor`, then `flow verify test` runs the tests and lists the screenshots they saved.
Widget tests save screenshots with `test/flow/screenshot.dart`; no device or emulator is needed for them.
MD
  echo "  added  ONBOARDING.md section \"Stack: Flutter\""
fi
