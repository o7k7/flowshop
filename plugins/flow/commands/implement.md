---
description: Implement one approved ticket (GitHub issue) end to end, test it and get it reviewed
argument-hint: <issue number>
---
Ticket: #$ARGUMENTS

Follow the workflow rules and the stack rules from the session start (`flow stack rules` prints the
stack rules again) and the project's CLAUDE.md.

1. Run `flow ticket show $ARGUMENTS`. If its status is `spec`, run `flow ticket spec-done $ARGUMENTS` (with
   `spec.approval=auto` it approves a spec without open questions). Stop unless the status is now `ready`
   (spec approved) or `in-progress` and assigned to me. Run `flow ticket list` and stop if a ticket in its
   "Depends on:" line is not `done`. If its spec lists `### Prerequisites` (an environment variable, a program,
   a service) and one is missing on this machine, tell me before you start.
2. Run `flow ticket claim $ARGUMENTS`. Stop if it is assigned to someone else.
3. Run `flow ticket branch $ARGUMENTS` (switches to the ticket's branch, which may already hold the spec's
   contract changes, or creates it, and merges the default branch in when the branch lacks its newer commits; it
   resolves conflicts in generated files by generating them again, and in `shared-specs/` docs where both sides
   only added text by keeping both). Then `git pull` if the branch exists on origin. If it says the merge
   conflicts, it undid it: stop and tell me the parts it lists. If it asks for a `git merge` (uncommitted
   changes kept it from merging), run it once they are committed; on a conflict, stop and tell me. If it
   refuses because of uncommitted changes, show them to me and stop: I decide whether to commit, stash or
   carry them.
4. Run `flow ticket context $ARGUMENTS`: the milestone and feature this ticket serves, the milestone's other
   tickets, what its dependencies built, the decisions tickets made, and what changed since the spec was
   approved. Before coding, check the spec against it: the names, messages, files and behavior the spec relies
   on must exist the way the dependencies built them, and the spec must agree with the decisions. Look names
   up with grep and open only where something differs; for a flagged commit, `git show --stat` first and then
   only the parts the spec relies on. Where they differ only in names or structure, follow the built code and
   the decisions.
   Never invent gameplay or business numbers or rules. If the spec, the data, the built code or a decision
   disagree on one, or the spec or the data lacks something you need, stop, ask me, and record the question
   with `flow ticket ask $ARGUMENTS "..."`; if the context lists the same question as open on a related ticket,
   do not ask it again: tell me this ticket waits for that answer. If I answer here in chat, save it with
   `flow ticket answer $ARGUMENTS Q<n> "..."`.
5. Implement what the spec describes (one that starts with `Size: small` gives only the rules, numbers and tests
   that matter; how the code is built is yours), in the places the stack rules say (contract changes first, then
   regenerate as the stack rules say; then logic; then UI/presentation built from code). Build only what this
   ticket owns: what another ticket in the context's list owns stays for it. When you choose something the
   spec leaves open that later tickets must follow too (a shared name or type, a component or pattern to
   reuse, a file layout, a UI convention), record it: `flow ticket decide $ARGUMENTS "<decision> (why)"`.
   Choices that stay inside this ticket need no record. Departing from a confirmed or changed decision needs
   me (ask); a proposed one you may replace with a new decision that says why.
6. Test until green:
   - add the tests the spec lists (logic and exploit cases, and the UI test with a screenshot if the
     ticket changes something visible)
   - `flow verify check`, then `flow verify test`. Long output comes shortened, with the path of the full
     log: grep that log for details instead of reading it whole.
   - Screenshots are images and cost many tokens: open them once, when the tests are green. Open this
     ticket's (`$ARGUMENTS-...`) and compare them with the acceptance criteria, and for a screen of SCREENS.md
     with its concept image (once); open another screen's only if this change touches that screen.
   - Exit code 3 means a check could not run (for example a tool is not installed):
     follow its message. If I must act (close an app), ask me and wait; if it cannot run on this machine,
     continue without it and say so in the retro note.
7. Tick the met acceptance criteria: write the full updated section to
   `.ticket-drafts/$ARGUMENTS-ac.md`, then `flow ticket section $ARGUMENTS "Acceptance Criteria" --file .ticket-drafts/$ARGUMENTS-ac.md`.
   If a ticked criterion's note defers something to a later ticket, carry it forward where the next spec reads it:
   log it on that ticket (`flow ticket log M "Note from #$ARGUMENTS: ..."`), or add it to
   `shared-specs/ARCHITECTURE.md` if it is a rule for every later ticket. Notes on a closed ticket are not read again.
   Then run `flow ticket set $ARGUMENTS review`.
8. Review: run `flow review prepare $ARGUMENTS`, then use the `flow:reviewer` subagent on ticket $ARGUMENTS,
   started with the model on the `Reviewer model:` line of that output, if there is one (otherwise the
   agent's own model). It writes `.ticket-drafts/$ARGUMENTS-review.md`; never edit that file yourself. Then
   `flow review post $ARGUMENTS`. Fix BLOCKER and MAJOR findings, rerun the tests and the review
   (at most 2 review rounds). If you disagree with a finding, record it with
   `flow ticket log $ARGUMENTS "Review disagreement: <finding> - <reason>"` before the next round.
   The second round is a recheck of those findings and of your changes since (a cheaper model); if the
   fixes rewrote much of the change, prepare it with `--full` instead.
9. Post a retro note: write at most 5 bullets to `.ticket-drafts/$ARGUMENTS-retro.md` (spec gaps or wrong
   assumptions, review false positives, slow or token-heavy steps, tool problems, one suggestion; skip
   empty ones). Anything only the lead can decide (UX, design, scope, priorities) goes in a bullet starting
   `- Lead: `; it stays listed in shared-specs/OPEN-QUESTIONS.md until the lead answers it. Then `flow ticket retro $ARGUMENTS --file .ticket-drafts/$ARGUMENTS-retro.md`.
10. When tests are green, the verdict is PASS and the retro note is posted, commit and push the ticket branch:
   - Run `git status` and stage only this ticket's changes: code, tests, regenerated files the stack rules
     say to commit (every one `flow verify` reported as changed: never restore or discard one because its
     diff looks like noise), assets the ticket added, and the ARCHITECTURE.md / BRIEF.md Status changes from this
     ticket. Never stage `.ticket-drafts/`, screenshots, build output, or changes that belong to another
     ticket or tool fix (leave those unstaged and mention them).
   - Commit on the ticket branch with the message `<Ticket title> (#$ARGUMENTS)` plus a short bullet
     list of what changed, ending with the attribution line from the session's instructions.
   - `flow ticket push` (moves the commits to a fresh branch if this branch's PR was already merged). Never
     force-push, amend or rewrite pushed commits; fix mistakes with a new commit. If the push fails, stop and tell me.
11. Leave the status at `review` and give me:
   - the commit hash and branch that were pushed
   - the screenshot paths, and what to look at if I want to judge the look and feel myself
   - any manual step that could not be done in code (should be rare; say why)
   - the PR command: `gh pr create --fill --body "Closes #$ARGUMENTS"`
   Do not open the PR. Merging the PR closes the issue (= done).
