---
description: For the lead - whole-project health check (drift between docs, data and code, milestone progress, scope, code health, process)
argument-hint: "[focus, e.g. 'economy drift' or 'M1 risks']"
---
Whole-project health check for the lead. Focus (optional): $ARGUMENTS

1. Run `flow health prepare` (writes `.ticket-drafts/health-input.md`).
2. Use the `flow:auditor` subagent. Start it with the model `flow model auditor` prints, if it prints one (otherwise the agent's own model). Tell it the facts file `.ticket-drafts/health-input.md` and the focus.
3. Show me its summary table and the findings as a table (id, state, finding, owner, proposal). Ask me to
   decide each: do (how), later, or skip (why). I may decide only some now.
4. Write each decision on the indented `Decision:` line under its finding in shared-specs/HEALTH.md, in my
   words. Run `flow ticket questions` so OPEN-QUESTIONS.md lists the undecided ones.
5. For each "do": name the command that carries it out (e.g. `/flow:content ...`, `/flow:refresh "..."`,
   `/flow:plan M1` for new tickets, `/flow:answer N ...`) and offer to start with the first. Change nothing
   yourself in this command.
6. Propose a commit message for HEALTH.md (I commit it on main, like PROCESS.md). Do not commit.
