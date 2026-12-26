---
description: Bring an existing project into the flow workflow - detect stacks and commands, add the flow files, write brief and architecture from what exists
argument-hint: "[notes, e.g. 'game, flutter + supabase']"
model: opus
---
Adopt this existing project into the flow workflow. The lead runs this once. Notes from the lead: $ARGUMENTS
For the docs part, read `${CLAUDE_PLUGIN_ROOT}/roles/designer.md` and follow it.

Ground rules: never change product code; never overwrite an existing file (only add, or append a section
after my OK); never commit to main; production stays untouched.

1. `git status` must be clean (else stop and tell me). `git switch -c flow/adopt`. Run `flow adopt detect`.
   Read README and the docs it lists (headings first for long files; CLAUDE.md fully).
2. Propose in one message: the product type (game or app), the stacks (`flow init` names), the extension plugins of
   `flow ext available` it would use, if any, and per stack
   which of the project's own commands should be its verify steps (`<stack>.check=`, `.test=`, `.build=`
   in .flow/config): always for a stack without a flow plugin, and where the project's command does more
   than the plugin's. Wait for my OK.
3. Run `flow init <type> --stack <s>... [--ext <name>]` (adds only missing files), then `flow upgrade` (adds the plugins
   and permissions to an existing .claude/settings.json). Add the agreed overrides to .flow/config.
   With supabase: show the `supabase.guard=` lines init added. For every stack: list targets and scripts
   that reach users or production in ways no scan sees (releases and tags that ship builds, store uploads,
   secrets, scripts using production env files or service keys) and ask me which to add as `guard=`
   lines (the flow plugin then blocks them for Claude, like the Supabase guard).
4. Brief: fill shared-specs/BRIEF.md from the project as it is (README, docs, store listing, code), one
   section at a time as /flow:brief does with a source document: draft, show, wait for OK. Features that
   exist already go into the Features table with milestone `M0` and the note `shipped`; planned work gets M1,
   M2... Unclear points become numbered questions under `## Open questions`.
5. Use the `flow:architect` subagent (model: `flow model architect`, if set) to write shared-specs/ARCHITECTURE.md as the code is now: layers, where
   the rules live, data flow, tests, build and release. Add a `## Gaps against the stack rules` list
   (candidates for tickets, not fixed now). Link existing architecture docs instead of copying them.
6. Design docs from what exists, never invented: game: GDD.md (features as built) and ECONOMY.md (numbers
   from the code or data files, each with its source path); app: PRODUCT.md (users, flows, screens).
7. Backlog, only after my OK: from TODO.md and open GitHub issues, propose tickets for the next milestone
   only (title, feature, one-line goal, source) as a table. If the status labels are missing, ask me before
   `flow ticket init`. Create the approved tickets with flow ticket; leave TODO.md as it is and add one line
   at its top that new work is tracked in GitHub Issues (after my OK).
8. Run `flow doctor` and `flow verify check`; report what fails. Do not fix product code in this command.
9. Show `git status` and `git diff --stat`. Commit only the flow files (shared-specs/, .flow/, .claude/,
   CLAUDE.md and ONBOARDING.md if they are new, the .gitignore/.gitattributes lines) on flow/adopt with
   "Adopt the flow workflow", push, and suggest `gh pr create`. I review and merge.
