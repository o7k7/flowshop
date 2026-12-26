# Stack rules (flow-flutter)

Flutter app or game in Dart, often next to a backend stack (e.g. Supabase). The app folder is the repo root
or `flutter.project=` in .flow/config.

## Layout
- `lib/`: app code by feature. Game or business rules in plain Dart classes (no widgets, BuildContext,
  I/O or clock of their own): unit-testable in milliseconds.
- `test/`: unit and widget tests. `test/flow/screenshot.dart` is tooling (screenshots from widget tests).
- `integration_test/`: runs on a device only; not part of `flow verify`.
- `assets/data/`: copy of `shared-specs/data/` when the project has game data (never edit the copy).

## Phases
- What each milestone contains comes from BRIEF.md; server work follows the backend stack's rules.

## Data
- Game data file (when the project has one): `shared-specs/data/balance.json`; schema
  `shared-specs/data/balance.schema.json` (the architect owns it). `flow verify data` copies it to
  `assets/data/`. Code folders to search for content ids: `lib/`, `test/`.

## Architecture rules (non-negotiable)
- Widgets render state and send user intents; rules and state changes live outside widgets, in the state
  management the project already uses (never add a second one).
- With a backend: amounts, prices, rewards and timers come from the server; the client shows them.
- No secrets in Dart code or assets: configuration through `--dart-define(-from-file)`; the anon key only.
- Generated code (`*.g.dart`, `*.freezed.dart`, l10n output) is regenerated, never edited by hand.
- A localized app keeps every user-visible string in its ARB files.
- `build()` stays pure: no I/O, no controllers created there; dispose what you create.

## Flutter from the command line
- `flow verify check` (flutter analyze + dart format check), `test` (flutter test, screenshots),
  `build [apk|appbundle|web|ios]` (debug build); `flow stack flutter run <args>` for anything else.
- Every UI ticket adds or updates a widget test: `phoneSize(tester)`, pump the screen with the state the
  criteria describe, check what is visible, `await screenshot(tester, '<N>-<what>')`. When the tests are
  green, open this ticket's PNGs (`<N>-...`) and compare them with the criteria. Screenshots are for looking;
  assertions are for checking.

## Testing
- Rules: unit tests with edge and exploit cases. Screens: widget tests for each state (loading, empty,
  error, data). Network and backend calls are faked in widget tests.

## Review checklist (stack)
- logic or state changes inside widgets; side effects in build(); missing dispose
- secrets or service keys in client code; the client trusting its own amounts
- hard-coded user-visible strings in a localized app; edited generated code
- screen criteria without a widget test and screenshot
- analyzer warnings silenced without a reason; unformatted code
