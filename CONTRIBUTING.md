# Contributing

Bug reports and small pull requests are welcome. For a larger change, open an issue first.

This repo is generated from another one. An accepted pull request is applied there and comes back with the next update,
with you as co-author, so your commit may not appear in the history unchanged.

## Rules
- Plugin files are shared by every project: nothing about one project in them.
- Scripts are bash with `set -euo pipefail`. They must run with macOS tools (bash 3.2, BSD `sed`): no `sed -i` without
  a suffix, no `sort -V`, no `mapfile`. They call sibling scripts by path, because hooks do not get a plugin's `bin/`
  on `PATH`.
- What a SessionStart hook prints must stay under 10,000 characters: keep `rules/*.md` short.
- Templates are copied into a project once and never overwritten.
- Bump `version` in the plugin's `.claude-plugin/plugin.json` for every change users should get.

## Tests
`tests/run.sh` runs in a temp folder with a fake GitHub CLI and never touches your GitHub or Claude Code setup. It needs
git, python3, jq and Node.js; the Flutter group is skipped without Flutter. Add a test for every fix, and check that it
fails without the fix.

To try a change in Claude Code without installing it:
```bash
claude --plugin-dir plugins/flow --plugin-dir plugins/flow-web
```
