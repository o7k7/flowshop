---
description: Implement the approved tickets one after another, unattended - each in a fresh session, dependencies merged first (with spec.approval=auto it writes and approves the specs too)
argument-hint: "[M1] [--only N,M] [--max N] [--budget USD] [--wait] [--watch] [--research] [--answer] | report | status | stop [--now]"
allowed-tools: Bash(flow loop:*)
---
Unattended implementation run. Arguments: $ARGUMENTS

If the arguments are `report`: run `flow loop report`, show its output as it is (the last run's report, with
what is open on its tickets now), then do step 5 only.
If they are `status`, `stop` or `stop --now`: run `flow loop $ARGUMENTS`, show its output as it is, and stop.

1. Run `flow loop --dry-run $ARGUMENTS` and show its output as it is. If it reports a problem (uncommitted
   changes, nothing to implement), stop there.
2. Tell me in at most 6 lines (8 with `--watch`) what the run does: each ticket gets `/flow:implement` in a fresh `claude -p`
   session in this checkout (so nobody should work in this checkout until it ends); a ticket that needs me
   is set `blocked` with its question and the loop moves on (once I answer, a later run resumes it); a ticket
   counts as done only when the loop's own tests pass and every criterion is ticked; it pushes `story/N-...`
   branches (with the default branch merged in first: a conflict blocks that ticket) and never merges a PR (if the
   dry run says the loop merges them, `loop.merge=`, my opt-in: it merges each finished ticket's PR, so the
   tickets after it go on in the same run; one GitHub refuses waits for me);
   it stops at the `--max` count or `--budget`, at the usage limit (unless
   `--wait`), when two tickets in a row fail for the machine, or when a ticket leaves the checkout unclean.
   With `--watch`, say that it does not exit after a run: it waits, checks GitHub every few minutes without
   using Claude, and starts the next run by itself once an answer or a merge lets a ticket go on, until no
   ticket could go on for `loop.watch_hours=` (12), every ticket is done, or I stop it; `loop.notify=` (if the
   dry run names it) tells me when it waits for me and when it ends.
   With `--only`, name the tickets it takes, and those the dry run lists under "Not taken of --only" with why.
   With research on, each ticket first gets notes on how similar products handle its
   feature (more tokens per ticket). If the dry run says the loop writes specs (`spec.approval=auto`), say
   that todo tickets get `/flow:spec` in a session of their own first, and their specs are approved without
   my review unless they have open questions. If it says research answers the questions (`--answer` or
   `loop.questions=research`), say that a question no longer blocks a ticket: the researcher answers it from
   similar products or the web, and the report lists those answers for me to confirm. If it says open questions
   that no rule or number depends on do not wait, say that the architect's recommendation is taken for those and
   listed for me to confirm. If it lists tickets under `Needs setup`, say first what is missing on this machine:
   those tickets are skipped unless I set it up, or give it to the loop with `loop.env_file=` (variables) or
   `loop.setup=` (a command run before each ticket). Never write a value or key into `.flow/config`. Tell me that
   `! flow loop status` shows where it is without a Claude turn, and `! flow loop stop` ends it after its
   current step (`--now`: at once). Ask me to confirm.
3. After my OK, run `flow loop $ARGUMENTS` with the Bash tool in the background (`run_in_background: true`).
   Do not read its output or the logs while it runs; this session waits for it to end. If I ask where it is,
   run `flow loop status` and show its output as it is. If I ask to stop it, run `flow loop stop` (it ends
   after its current step, with its report), or `flow loop stop --now` only if I say at once. Never stop its
   process yourself, and never commit, stash or discard the work of the ticket it was on: the next run
   resumes it.
4. When it ends, show its report as it is: from the last line starting `Loop report` to the end. Leave out
   the progress lines above it, and do not read the logs or the tickets: the report already has the questions,
   decisions and lead points. With `--watch` there is a report per run: before the last one, list the earlier
   runs' `Loop report` lines, and end with the line that says why the watch ended.
5. Then offer in one line each, only for what the report lists: answering the questions (`/flow:answer`),
   deciding the decisions and lead points (`/flow:answer N D1 ok`), opening the PRs, adding the `loop.allow=`
   lines it names for denied commands to `.flow/config`, setting up what `Needs setup` names. Do not open or merge
   pull requests unless I ask.
