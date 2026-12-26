# Stack rules (flow-web)

JavaScript or TypeScript in the browser (e.g. a Three.js game), optionally shipped as a mobile app with
Capacitor. The project folder is the repo root or `web.project=` in .flow/config.

## Layout
- Game or business rules in plain modules with no DOM, canvas, WebGL, timers or network of their own
  (time comes in as a parameter): testable with node in milliseconds.
- Rendering (Three.js scene, DOM, UI) reads state and sends intents to the rules; it never changes game
  state itself.
- `tests/`: unit tests (npm test) and UI tests in a real browser; `tests/flow/browser.mjs` is tooling
  (finds Chromium on any OS, saves screenshots to `test-output/screenshots/`).
- Capacitor (when `capacitor.config.*` exists): the web build output (`webDir`) is the app; `android/` and
  `ios/` are generated native projects: change their config through Capacitor, not by hand.

## Phases
- What each milestone contains comes from BRIEF.md; server work follows the backend stack's rules.

## Data
- Game data file (when the project has one): `shared-specs/data/balance.json`; schema
  `shared-specs/data/balance.schema.json` (the architect owns it); `web.data_dir=` is where
  `flow verify data` copies it. Code folders to search for content ids: `src/`, `tests/`.

## Architecture rules (non-negotiable)
- With a backend: amounts, prices, rewards and timers come from the server; the client shows them.
- No secrets in client code: only public keys (e.g. the Supabase anon key) reach the browser.
- No per-frame allocations in the render loop; dispose Three.js geometries, materials and textures you
  replace; pause work when the page or app is hidden.
- Mobile first when the app ships with Capacitor: touch input, safe areas, upright phone layout, and
  every external link or permission through a Capacitor plugin.
- Every user-visible string goes through the project's i18n when it has one.

## Web from the command line
- `flow verify check` (lint/typecheck when present, else node --check of every module), `test` (npm test,
  then UI tests: test:ui, test:e2e, test:play, shots or `web.ui=`), `build [web|android|ios]`.
- Every UI ticket adds or updates a browser test: open the page at phone size (`phone`), act like a player,
  check what the criteria say is visible, `await screenshot(page, '<N>-<what>')`. When the tests are
  green, open this ticket's PNGs (`<N>-...`) and compare them with the criteria. Console errors fail the test.

## Testing
- Rules: unit tests with edge and exploit cases. UI: browser tests for each screen state.

## Review checklist (stack)
- game state changed by rendering or UI code instead of the rules
- secrets in client code; the client trusting its own amounts
- allocations or undisposed GPU resources in the render loop; work continuing in the background
- hard-coded user-visible strings in a localized app; desktop-only input in a mobile app
- screen criteria without a browser test and screenshot; hand edits in generated android/ or ios/ files
