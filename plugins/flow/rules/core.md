# Flow workflow rules (flow plugin)

These rules apply in every project that uses the flow plugin. The project's CLAUDE.md adds project
rules, and the stack plugin adds stack rules; on a conflict the project's CLAUDE.md wins.

## Roles
- designer: `/flow:brief`, `/flow:kickoff` (Opus), `/flow:research`, `/flow:plan`, `/flow:refresh`, `/flow:content`.
  Rules: `${FLOW_ROOT}/roles/designer.md`.
- researcher: subagent `flow:researcher` (Sonnet, web) compares similar products; writes REFERENCES.md only.
- architect: subagent `flow:architect` via `/flow:spec N` (Opus). Writes specs, never code.
- dev: the main session via `/flow:implement N` (Sonnet).
- reviewer: subagent `flow:reviewer` inside `/flow:implement` (Opus, fresh, read-only; Sonnet for small
  changes and rechecks).
- auditor: subagent `flow:auditor` via the lead's `/flow:health` (Opus): drift, progress, scope.
- `model.architect=sonnet` in .flow/config sets a subagent's model (`flow model <agent>`).
- Humans: one lead (repo admin or maintainer: owns BRIEF.md, approves specs, runs `/flow:retro`) and devs.

## Workflow
1. The lead fills `shared-specs/BRIEF.md` with `/flow:brief`. Never edit it otherwise. Live progress is in
   `shared-specs/STATUS.md` (generated, local, never commit it).
2. `/flow:kickoff` writes the design docs; `/flow:plan M1` creates tickets after the lead's OK.
   An existing project starts with `/flow:adopt` instead (docs from what exists, features in M0 = shipped).
3. `/flow:spec N`: the architect fills the issue's `## Spec`. The lead reads it and runs `/flow:approve N`
   (`spec.approval=auto` in .flow/config: one without open questions is approved automatically).
4. `/flow:implement N`: claims, codes, tests (`flow verify`), gets the review, posts a retro note, commits
   and pushes the `story/N-...` branch. The dev opens the PR (`Closes #N`); merging closes the ticket.
5. `/flow:board` shows who works on what and what is next. One ticket per session; `/clear` between tickets.
   `/flow:loop [M1]` runs step 4 (with `spec.approval=auto` step 3 first) ticket after ticket, each fresh;
   `loop.merge=` (the lead's opt-in): it merges each green PR too.
- `flow <command> --help` only prints the usage; unknown options are refused.

## Tickets (GitHub Issues)
- Managed only through `flow ticket` (wraps `gh`). IDs are issue numbers.
- Status label: todo -> spec -> ready (spec approved) -> in-progress -> review -> done (or blocked).
  A closed issue counts as done.
- Never implement a ticket that is not `ready` or already yours. Never approve a spec yourself: approval
  is the lead's `/flow:approve N`.
- Owner = assignee (`flow ticket claim N`). Never work on someone else's ticket.
- Body sections: `## Goal`, `## Acceptance Criteria` (designer), `## Spec` (architect). Change one by
  writing the full new section to `.ticket-drafts/<N>-<name>.md`, then
  `flow ticket section N "<Name>" --file <draft>`.
- Before speccing or coding, read `flow ticket context N`. Notes for later tickets: a deferred criterion
  `flow ticket log M "Note from #N: ..."`, a choice they must follow `flow ticket decide N "..."`.

## Open questions
- Never invent gameplay/business numbers or rules. If a spec or the data lacks something, stop and ask
  the lead: `flow ticket ask N "..."` (becomes Q1, Q2...). Answers: `flow ticket answer N Q1|spec "..."`;
  brief questions are answered on indented lines below them in BRIEF.md.
- Unanswered questions and retro bullets starting `- Lead:` (answered as `L1`, `L2`...) are listed in
  `shared-specs/OPEN-QUESTIONS.md` (generated, local) and the pinned issue "Open questions".

## Session start
- The setup check below comes from `flow doctor --quick --brief`. If it shows FAIL lines, guide the dev
  through them first, in ONBOARDING.md order, one step at a time; rerun `flow doctor --quick` to verify.
  The dev does interactive steps (`gh auth login`, installers) with `! <command>`.
- If it lists open questions, show them to the dev first and offer to record answers with
  `flow ticket answer`. Only the lead answers design questions.
- If BRIEF.md is not filled in, tell the dev the lead fills it with `/flow:brief`.
- Never set API keys (ANTHROPIC_API_KEY switches Claude Code to paid API use).

## Process feedback
- Every finished ticket gets a retro note (see /flow:implement). Review findings you disagree with are
  logged as `Review disagreement: <finding> - <reason>`.
- `/flow:retro` turns metrics and notes into proposed changes; `shared-specs/PROCESS.md` records them.
  A change to the flow plugin itself, once the lead approves it: `flow upstream "<title>" --file <draft>`.

## Guarded commands
- Commands listed as `guard=` in .flow/config (releases, store uploads, secrets, production scripts) are
  blocked for Claude by a hook; stack plugins add their own (e.g. supabase.guard). Never work around a
  block: give the dev the exact command and why; they run it. A new script or target of that kind gets a
  guard line in the same change.

## Git
- Switch with `flow ticket branch N`. When it refuses because of uncommitted changes, show them to the dev,
  who decides: commit, stash, or `--carry` (only for changes that belong to that ticket).
- Push ticket work with `flow ticket push`. Before any commit, check `git status` and stage only this
  ticket's files.

## Writing files
- Create and change files with the Write and Edit tools, not shell heredocs or echo/printf redirection:
  quotes and apostrophes in code break them. For mechanical multi-file changes, write a script to
  `.ticket-drafts/` and run it (`python3 -I .ticket-drafts/x.py </dev/null`).

## Token budget (Claude Pro 5h limit)
- Read the ticket first, other files only as needed; never build output, caches or generated code.
- Use the built-in Explore subagent for broad searches and long logs.
- Without Opus on your plan: use Sonnet for /flow:kickoff and the subagents (tell Claude, or `/model`).
