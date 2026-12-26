# Guide

How each part works. Start with the [README](../README.md).

## Commands

| Command | Who | Does |
|---|---|---|
| `/flow:init` | lead | sets up a new repo (docs, `.flow/config`, plugin settings, stack files); type `game` or `app` |
| `/flow:adopt` | lead | brings an existing project in: detects stacks and commands, adds the flow files, writes brief and architecture from what exists (shipped features in M0), backlog to tickets only after OK |
| `/flow:brief`, `/flow:kickoff`, `/flow:plan M1`, `/flow:refresh`, `/flow:content` | lead | design: brief, design docs, tickets, changes, game content |
| `/flow:research [products: focus]` | lead | the researcher subagent compares similar products with our design (web) and suggests what to take, change or avoid; the lead decides each (`REFERENCES.md`) |
| `/flow:spec N` | dev | the architect subagent writes the spec on the issue; for a small ticket (about 100 changed lines, nothing new in contract, tables or screens) a short one, at most 40 lines, marked `Size: small` |
| `/flow:approve N` | lead | approves a spec (repo admin/maintainer only; refuses while questions are open); `spec.approval=auto` in `.flow/config` skips this review |
| `/flow:implement N` | dev | claim, code, `flow verify`, review, retro note, commit + push |
| `/flow:loop [M1] [--only N,M] [--max N] [--wait] [--watch] [--research] [--answer]` | dev | `/flow:implement` for the approved tickets one after another, unattended; with `spec.approval=auto` it writes the specs too, with `--answer` research answers open questions (see below) |
| `/flow:answer N spec\|Q1\|L1\|D1 ...` | lead | answers open questions and confirms or changes decisions (`shared-specs/OPEN-QUESTIONS.md`) |
| `/flow:board`, `/flow:doctor`, `/flow:retro` | anyone / lead | status, setup check, process retrospective |
| `/flow:milestone [M1]` | anyone | progress of every milestone, or one milestone's tickets by state, its features without tickets and what is next |
| `/flow:next [M1]` | anyone | the next ticket to spec (milestone order, dependencies respected) with its goal; specs it on request |
| `/flow:health [focus]` | lead | the auditor subagent checks the whole project: drift between docs, data and code, milestone progress, scope, code health (`HEALTH.md`) |

Agents and commands call the `flow` CLI (`flow ticket`, `flow review`, `flow doctor`, `flow verify`,
`flow init`), which the plugin puts on Claude's PATH; each stack adds `flow-stack-<name>` (run as `flow stack <name> ...`),
each extension its own tools.

## Project files

A flow project keeps only its own things: `CLAUDE.md` (project rules, win over plugin rules), `ONBOARDING.md`,
`shared-specs/` (brief, design docs, data, `PROCESS.md`; generated locally and not in git: `STATUS.md`,
`OPEN-QUESTIONS.md`), `.flow/config`
(product type, stacks and extensions), `.claude/settings.json` (enables the plugins, permissions) and its code.
Workflow and stack rules arrive at every session start from the plugins' SessionStart hooks.

## Stacks

A project lists its stacks in `.flow/config`, e.g. `stacks=web` or `stacks=flutter supabase` (frontend +
backend). `flow verify check|data|test|build` runs the step in every stack, in that order; any step can be
replaced by the project's own command: `flutter.test=make test`, `web.shots=npm run shots`.
Each stack's output is saved to `.ticket-drafts/verify-<stack>-<step>.log`; outside a terminal (inside Claude
Code) output longer than 80 lines (`FLOW_VERIFY_LINES`) or 12000 characters (`FLOW_VERIFY_CHARS`) is shortened
to the step headers, screenshot lines, error lines, `FLAKY:` lines and the end, with lines cut at 300 characters,
to save tokens. A stack's own commands run as `flow stack <name> <command>`, e.g. `flow stack web setup`.

## Subagent models

Each flow subagent has a default model (architect, reviewer, auditor: Opus; researcher: Sonnet). A
project can change one in `.flow/config`, e.g. `model.architect=sonnet`; `flow model` shows the result.
When a review asks for changes, the next one is a recheck: the reviewer gets its earlier findings and only the
changes made since, on Sonnet (`model.recheck=`); `flow review prepare N --full` reviews everything again.
A small change (at most 150 changed lines, `review.small_lines=`; 0 turns it off) that touches no contract
(`.proto`) or database (`.sql`) file is reviewed on Sonnet too (`model.small_review=`); a project that set
`model.reviewer=` keeps that model for every first review unless it also sets `model.small_review=`.
The designer commands that write the design docs and tickets (`/flow:kickoff`, `/flow:adopt`, `/flow:plan`,
`/flow:refresh`) run on Opus; the rest of the session uses the project's model (Sonnet from `flow init`, or
from `flow upgrade` in a project that kept its own `.claude/settings.json` without a model). That main
session is not a subagent: it is the one that writes the code in `/flow:implement`. `loop.model=` gives
`flow loop`'s sessions another model than your own; without it they use the project's.

## Unattended runs: /flow:loop

`/flow:loop [M1]` runs `/flow:implement` for the approved tickets one after another, each in a fresh
`claude -p` session (the same as `/clear` between tickets), and waits in the background until it ends. The
steps stay the same: only `ready` tickets whose dependencies are merged (your unfinished one first), the same
tests and fresh reviewer, a pushed `story/N-...` branch per ticket. `--only 112,115` takes only those tickets
(with a milestone, only those of them in it): a listed one whose dependency is not merged waits for it, and
`--dry-run` says why a listed one is not taken (done, blocked, waiting for the lead, no such ticket). What changes
when nobody watches:
- a ticket that needs the lead (a question, a check that cannot run, a review still failing after 2 rounds)
  commits its work as WIP, is set `blocked` with the reason on the issue, and the loop goes on with the next
  one; once the lead has answered all its questions, the next run resumes it (one blocked while being
  implemented; `loop.resume_answered=off`: `flow ticket set N ready` by hand);
- a ticket counts as done only when the loop sees it: its own `flow verify check` and `test` pass and every
  acceptance criterion is ticked (`loop.verify=off` skips the tests); otherwise it is set `blocked` with why.
- other things go wrong when nobody watches: a session that hangs is stopped at `loop.ticket_minutes=` (120,
  with what it started), and an API or network error is retried in the same session (`loop.retries=`, 2;
  `loop.fallback_model=` for when the model is busy). A session that ran but did not finish is asked once to
  commit its work as WIP and end blocked; in a clean checkout the loop goes on, and a ticket whose last 2
  runs failed is set aside. Two tickets in a row blocked by the machine (`setup:` reasons, denied commands) or
  not finished stop the loop; the report names denied commands with the `loop.allow=` line to add, or says
  that no line allows them (a loop, some heredocs: Claude Code refuses those whatever is allowed).
  `--budget` / `loop.budget=` caps the run in USD, `loop.ticket_budget=` each session;
- decisions the spec left open that later tickets must follow are recorded on the ticket (`flow ticket
  decide`): later tickets follow them, and the lead confirms or changes them afterwards (see below); choices
  that stay inside the ticket are `- Assumption:` bullets in its retro note, for the PR review;
- what a ticket needs on the machine is checked before its session, not found out in it: the architect lists it
  in the spec under `### Prerequisites` (`env: GAME_TEST_DATABASE_URL`, `cmd: docker`,
  `service: postgres (127.0.0.1:5432)`). `--dry-run` and the start of a run name what is missing for the tickets
  it would take, while you are still there; a ticket that still misses something when its turn comes is skipped
  (no session to implement it, its status stays, the report's "Needs setup" says what), and the next run, or
  `--watch` by itself, takes it once it is there. The loop can set things up itself:
  ```
  loop.env_file=.env.loop            # KEY=value lines for the sessions and the loop's flow verify; must be
                                     # gitignored, or outside the project (~/game.env)
  loop.setup=docker compose up -d    # before each ticket is implemented (at most 10 min); services then get
                                     # 30 s to answer
  ```
  The environment's own values win over the file's; `PATH`, `FLOW_*`, `CLAUDE*` and `ANTHROPIC_*` lines in it
  are ignored;
- permissions: file edits, the flow commands, the git commands a ticket needs and the stacks' own commands
  (a stack plugin's `loop-allow`) (`.flow/config`
  `loop.permission_mode=acceptEdits|auto|dontAsk`, more with `loop.allow=Bash(npm test:*)` lines: `x:*`
  allows `x` alone or followed by a space, `x*` anything after `x`); approving
  specs, pull requests, `git push` outside `flow ticket push`, reset, stash, rebase and checkout are denied;
- sessions run subagents (architect, reviewer) and commands in the foreground: `claude -p` ends with the
  session's turn and kills what still runs in the background. Bash gets 30 minutes per command by default and
  60 at most, for a full test run (`BASH_DEFAULT_TIMEOUT_MS=` / `BASH_MAX_TIMEOUT_MS=` in the environment);
- it stops at `--max` (`loop.max=`, default 5) or `--budget`, when a ticket leaves the checkout unclean, and
  at the usage limit (`--wait`: waits until the reset time the limit's message names and resumes; a reset
  more than 6 hours away, such as the weekly limit's, stops it; without a reset time, 30 minutes, up to 10
  times); rerunning resumes where it stopped.
- `--research` (or `loop.research=on`; off by default): before coding, the researcher subagent looks up how
  up to 3 similar products from the brief handle the ticket's feature (screens, feedback, flow, edge cases,
  player complaints) and writes short sourced notes, posted on the ticket as "Rival notes". The session uses
  them only for what the spec leaves open; rules, numbers and scope stay the spec's, and ideas that would
  change them become `- Lead:` points. Only the subagent reads the web. It costs more tokens per ticket.
- `--answer` (or `loop.questions=research`; off by default): a question about a number or rule does not block
  the ticket. The researcher looks at how the brief's similar products handle it (or searches the web when
  none are named) and picks the answer that fits our own numbers and design; the session records it as a
  `[researched]` decision (sources posted on the ticket), later tickets follow it, and the report's
  "Researched" section, first in the report, lists it for you to confirm or change: lowest confidence first,
  with what is built on it, and the PRs that use it say so. One researcher takes up to 5 questions, reading
  the design docs once for all of them. Spec sessions do the same for open questions, then continue the same
  architect with the answers: it edits its spec with everything it read still in its context, instead of
  writing it again. Only a question research cannot
  answer still blocks;
- research cannot say how the project divides its work ("which later ticket ports these two intents?"). With
  `--answer` (or `loop.questions=recommended`: only this, no research) and `spec.approval=auto`, a spec whose
  only open questions are marked `[no rule or number]` by the architect, each with a `Recommended:` answer, does
  not wait: `flow ticket spec-done` records each recommendation as a `[recommended]` decision, moves the
  questions to the spec's "Recommended answers", and the loop goes on. The report's "Recommended" section lists
  them to confirm or change. With any other question left, or when the spec's text leaves the marked one open,
  you answer them all as before;
- a question already open on a related ticket is not asked again (`flow ticket context` lists them), and a
  ticket you unblock during a run runs again in that run. A ticket that ran and comes up again in the same
  run otherwise (set back to ready meanwhile) is skipped, and the run goes on with the others.
- untracked files a run leaves in the checkout (an engine's temporary scene, test output) do not stop the
  loop: after the run committed its work (or the session was asked to save it), they are moved to
  `.ticket-drafts/loop/leftovers/<N>-<time>/`, kept as they were, noted on the ticket and in the report's
  "Moved aside" part. A changed tracked file still stops it.
- with `spec.approval=auto` (below) it also takes todo tickets whose dependencies are merged: `/flow:spec` in
  a session of its own first; a spec without open questions is approved and implemented in the next session,
  one with open questions waits for the lead (the summary lists them) and the loop goes on. Once the lead
  answers them (`/flow:answer N spec "1) ... 2) ..."`), the next run has the architect apply the answers.
- `--watch` keeps the loop on: instead of exiting when the rest waits for you, it checks GitHub every
  `loop.watch_minutes=` (10; no Claude usage) and starts the next run once an answer or a merge lets a ticket
  go on. It ends after `loop.watch_hours=` (12) with nothing to do, when every ticket is done, at `--budget`
  (over all its runs; `--max` counts per run), with `flow loop stop`, or when something needs a person.
  `flow loop status` shows what it waits for.
- `loop.notify=<command>` tells you when a run ends, and when the watch starts waiting for you or ends: the
  report comes on stdin, one line in `$FLOW_LOOP_SUMMARY`, and `.env`'s `FLOW_NOTIFY_*` variables are passed
  in, so a webhook URL stays out of `.flow/config`:
  ```
  loop.notify=curl -fsS -d @- "$FLOW_NOTIFY_URL"            # phone, via ntfy.sh
  loop.notify=notify-send "flow loop" "$FLOW_LOOP_SUMMARY"  # Linux desktop
  ```
PRs are left to you (`loop.pr=open` opens them); merging stays a human step, and tickets that depend on an
unmerged one wait for it. Unless you opt in to `loop.merge=merge` (or `squash`, `rebase`): then the loop merges a
finished ticket's PR itself, once its own tests pass, every criterion is ticked and the reviewer passed it, so the
tickets after it go on in the same run; a PR GitHub refuses to merge (a required check, a conflict) waits for you. The loop works in the current checkout: do other work in a separate worktree
meanwhile. `flow loop --dry-run` shows what it would start with. Each ticket's line ends with its minutes
and cost. The run ends with a short report of what is left for you, each part only when it has something:
the counts, time, cost and why it stopped; the PRs to merge (and what each lets run); the questions to answer
(the blocked tickets' and the specs'), with why each ticket is blocked; the decisions and `- Lead:` points to
decide; what is missing on this machine; the specs nobody reviewed (`spec.approval=auto`); what did not finish, with its session; and what the
next run takes and what waits for merges. `flow loop report` (`/flow:loop report`) shows the last run's
report again, with what is still open on its tickets. `flow loop status` shows where a run is (ticket, step,
minutes, cost so far, what it finished) from local files only, so `! flow loop status` costs no Claude turn.
`flow loop stop` ends a run after its current step, with its report; `flow loop stop --now` (or Ctrl-C) stops
it at once and leaves the ticket's work uncommitted on its branch for the next run to resume (do not commit
it by hand). One run per checkout. Each run is a line in `.ticket-drafts/loop/runs.jsonl`
(run, ticket, step, result, reason, minutes, cost, turns, session id, branch, PR, flow version, sessions,
denied commands), the run as a
whole in `last-run.json`; `claude --resume <session id>` opens a run's session to see what it did, and the
session's log and reply are in `.ticket-drafts/loop/`.

### Without the lead's spec review: spec.approval=auto

By default the lead reads every spec and approves it (`/flow:approve N`). A lead who does not want that sets
`spec.approval=auto` in `.flow/config` and pushes it (ticket branches start from the default branch; `flow
loop` keeps the mode it starts with for the whole run). `flow ticket spec-done N`, which ends every
`/flow:spec`, then sets a written spec without open questions to `ready` and notes on the issue that the lead
has not reviewed it. A spec with open questions still waits for the lead's answers (`/flow:answer N spec ...`, then
`/flow:spec N`). `/flow:loop` then takes a milestone from todo to pushed branches: each todo ticket gets its
spec and its implementation in two fresh sessions. The decisions, `- Lead:` points and the PR review stay the
lead's checks. `flow doctor` shows the mode; `spec.approval=lead` (or no line) is the default.

## Token use

`flow usage` reads the transcripts Claude Code keeps on this machine (`~/.claude/projects`, about 30 days) and
prints, per flow command run (`--by ticket`, `--by session`): the API-equivalent cost at list prices of the
main session and of each subagent with its model, the images read (screenshots), and how much `flow verify`
and `flow ticket show` printed. Each response is counted once (Claude Code logs one line per content block).
A command without a ticket of its own (`/flow:brief`, a plain prompt) takes the ticket it claims; when a
session goes on to the next ticket, that is a new row in parentheses, `(/flow:implement)`, and each subagent
counts for the ticket whose drafts it wrote or read. The last line checks the total against Claude Code's
own: a few percent more, for calls the transcripts don't record (compaction, session titles). Claude Code
saves its total only when a session exits, so the check covers what it saved and names the rest (sessions
still open, closed without exiting or cut off by a reboot).
Most of what long sessions cost is the context they carry from ticket to ticket: every call re-reads it.
So a session that carries over 100k tokens and starts another ticket (`flow ticket claim` or `branch`) is
stopped once: Claude records what later tickets need (decisions, the project's CLAUDE.md) and offers
`/clear`; when you say to go on in that session, it does (`session.one_ticket=off` in `.flow/config`: never).
Nothing is billed on a Pro or Max plan, but cost is the closest measure of what a ticket takes from the
usage limit. `/flow:retro` compares it per ticket with the last retro. Only totals are printed, never text.
Each row says how it ran: by hand, or by `flow loop` (its `runs.jsonl`); `--via loop|hand` keeps one kind.
Each session's start text names the plugin versions (since flow 0.28.0), so `flow usage --by version` gives
tickets, cost and the median cost per ticket for each flow version: the before and after of a change. A
baseline: five or more tickets on one version, run the same way (the loop's runs are the most alike).

## The big picture: context and decisions

Each ticket is specced and coded in a fresh context, so two tickets could fill the same gap in their specs
differently. Two things keep them in line:
- `flow ticket context N` prints what the architect and `/flow:implement` read before speccing or coding a
  ticket: the milestone's goal and the feature (from BRIEF.md, and where the design docs name it), the
  milestone's other tickets, what each dependency built (merged or on its branch, and the files it changed),
  the decisions tickets made, and what changed since the spec was approved (dependencies merged or changed,
  design docs, decisions). A spec that no longer fits in a rule, a number or behavior is a question for the lead.
- `flow ticket decide N "<decision> (why)"` records a choice the spec left open that later tickets must
  follow (a shared name, component, pattern or UI convention) as `Decision D1` on the ticket, so every branch
  and session sees it at once, merged or not. Proposed decisions are listed in OPEN-QUESTIONS.md, counted
  apart from the open questions; the lead confirms one with `/flow:answer N D1 ok` or changes it with
  `/flow:answer N D1 <what instead>` (later tickets then follow the answer; the command names the tickets whose
  code may follow the old one). `flow ticket decisions` lists them all, and the reviewer checks the change
  against them: only the lead departs from a confirmed or changed decision.
- `flow ticket depends N M...` adds tickets to N's `Depends on:` line. The architect runs it when the spec
  builds on a ticket that is not merged yet, so `flow loop` (and `flow ticket next`) wait for that merge, also
  for a spec the loop has just written and approved itself. It refuses a ticket that depends on N already, and
  notes each change on the ticket; `flow ticket depends N --drop M` takes one off again (one N does not need).

## Versions, branches and feedback

- `flow init` pins the plugin versions in `.flow/config` (`min.flow=`, `min.flow-<stack>=`). `flow doctor` and
  the session-start check FAIL on a machine whose plugins are older, with the update command. Raise the
  numbers when the project starts relying on a newer release.
- `flow ticket branch N` refuses to switch while unrelated changes are uncommitted (they would land in the
  ticket's commits); `--carry` takes them along on purpose. It fetches origin first, starts a new branch from
  the default branch (or from the branch of the ticket's one unmerged dependency), and merges the default
  branch in when tickets merged since are missing from the branch. A merge that conflicts only in generated
  files (`flow stack generated`) takes the default branch's side and generates them again (`flow stack
  regen`). A project adds its own generated paths with `generated=<pathspec>` lines in `.flow/config`. In docs under `shared-specs/` where both sides only added text (two specs each adding a section to
  ARCHITECTURE.md), it keeps both, the default branch's first, and notes it on the ticket. Any other conflict
  (a line both sides changed, the same heading added by both, code, data) is undone, the conflicting files and
  parts are listed, and it exits 3.
  `flow loop` does this before each ticket's session: a conflict blocks the ticket without a session.
- `flow ticket push` pushes the ticket branch; if that branch's PR is already merged, the new commits go to
  a fresh `<branch>-2` with its own PR instead of disappearing into a merged branch.
- `flow upgrade` (the lead, on main, after updating the plugins) brings an existing project up to the
  installed versions: moves generated files out of git, raises `min.flow`, adds new permissions. It never
  commits; review and commit the result.
- `flow upstream "<title>" --file <draft>` files an improvement for the plugins as a public issue in the flowshop
  repo (`upstream=` in `.flow/config`, default `o7k7/flowshop`). `/flow:retro` uses it for the upstream
  changes the lead approves.

## Writing a stack adapter

A stack plugin `flow-<name>` ships `bin/flow-stack-<name>` with these verbs (the core calls them):
`rules` (stack rules + review checklist, < 6,500 chars), `review-paths` (git pathspecs, one per line),
`doctor [--quick] [--brief]` (lines `  ok|warn|FAIL  ...`), `verify check|data|test|build` (exit 0 ok,
1 failed, 3 cannot run; 0 with a note for a step the stack has nothing to do for), `init` (seed the stack's
files, never overwrite), optionally `loop-allow` (the commands `flow loop`'s sessions may run, as permission
rules one per line, e.g. `Bash(dotnet test:*)`), `generated` (the files the stack generates from others, as git
pathspecs one per line) with `regen` (generate them again: a merge that conflicts only there is resolved with
it; `FLOW_REGEN_FILES` names the files that conflicted, one per line, so a slow step can run only when needed;
unset when run by hand), plus a SessionStart hook that prints its rules when `.flow/config` lists it.

## Writing an extension

An extension plugin `flow-<name>` adds tools and commands around the workflow, without a build or tests of its own
(that is a stack). A project names it in `.flow/config` (`extensions=<name>`; `flow ext add <name>` does it). It ships
`bin/flow-ext-<name>`, which gets the core plugin's folder in `FLOW_ROOT`, with these verbs. Only `tools` and `version`
are required: a verb it does not have exits 2 (whatever it prints then is not shown) and adds nothing.
- `tools`: one line per tool, `  <tool> <arguments>  <what it does>`. `flow <tool> ...` then runs
  `flow-ext-<name> <tool> ...`. A core tool's name is never replaced.
- `version`: the plugin's version, pinned as `min.flow-<name>=` by `flow upgrade`.
- `guide <command>`: Markdown that a `/flow:` design command (brief, kickoff, plan, refresh...) follows on top of its own
  steps; `guide designer`: what it adds to the designer role.
- `permissions`: the rules its tools need, one per line: `allow Bash(flow <tool>:*)`, and `ask ...` for what spends
  money or changes something outside the project. `flow ext add` and `flow upgrade` write them to
  `.claude/settings.json`; `flow doctor` FAILs while an `ask` rule is missing there.
- `before-verify <step>`: runs before the stacks' `flow verify` step (exit 0 ok, 1 failed, 3 cannot run).
- `init` (seed its files, never overwrite), `doctor [--quick] [--brief]` (lines `  ok|warn|FAIL  ...`), `due` (reminders
  for `/flow:board`), `agents` (its subagents, `<agent> <default model>` lines, for `model.<agent>=`).

Plus a SessionStart hook that prints its rules when `.flow/config` lists it. From a marketplace of your own, name the
plugin yourself in a project's `.claude/settings.json` (`"flow-<name>@<marketplace>": true` in `enabledPlugins`, and the
marketplace in `extraKnownMarketplaces`): flow writes only its own marketplace's plugins there.
