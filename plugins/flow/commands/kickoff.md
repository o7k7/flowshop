---
description: Read BRIEF.md, ask open questions, then write the design docs (game - GDD.md, ECONOMY.md, data; app - PRODUCT.md)
model: opus
---
Read `${CLAUDE_PLUGIN_ROOT}/roles/designer.md` and act as the designer. Kickoff. Extra notes from the lead: $ARGUMENTS

1. Read shared-specs/BRIEF.md, brief-source (if any), GDD.md, ECONOMY.md, and the game data file and its schema
   named in the stack rules' Data section (`flow stack rules`).
2. If BRIEF.md names similar products (`## Similar products`) that shared-specs/REFERENCES.md does not cover
   yet, use the `flow:researcher` subagent first (model: `flow model researcher`, if set). Show its suggestions as their own list next to the brief
   questions of step 3; I decide each on its `Decision:` line in REFERENCES.md. Only take and change
   decisions count for GDD, ECONOMY and data; undecided suggestions wait.
3. List what is missing, unclear or contradictory in the brief as numbered questions, one question per
   unindented line (skip ones that already have an indented answer below them and apply those answers;
   a `Proposed: ...` default goes on an indented line and only counts once I confirm it), append them under
   "## Open questions" in BRIEF.md, and stop until I answer (I will run /flow:kickoff again).
   If nothing is unclear, or the questions are answered, continue.
For an app (`type=app` in .flow/config): instead of steps 4-6, write shared-specs/PRODUCT.md (users and
flows, screens, features by ID, data) and go to step 7.
4. Write shared-specs/GDD.md: pitch, core loop, every feature from the Features table by ID,
   progression per milestone.
5. Write shared-specs/ECONOMY.md: resources, buildings, timers and rates for M1 features,
   with formulas and a sanity check of the first 7 days of play.
6. Write the M1 numbers into the game data file (in its schema's format), then run
   `flow verify data` to check it parses. List any field the schema is missing instead of inventing one.
7. Summarize what you wrote, every assumption you made, and which reference decisions you applied. Tickets come
   next, from /flow:plan.
