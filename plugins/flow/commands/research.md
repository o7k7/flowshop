---
description: Compare similar products with our design (web research) and decide what to take, change or avoid
argument-hint: "[products and focus, e.g. 'Game A, Game B: alliances'] or decisions, e.g. 'R1 take, R2 skip: too grindy'"
---
Read `${CLAUDE_PLUGIN_ROOT}/roles/designer.md` and act as the designer. Request: $ARGUMENTS

1. If the request only gives decisions on existing suggestions (e.g. "R1 take, R2 skip: too grindy"), skip to
   step 4.
2. Use the `flow:researcher` subagent. Start it with the model `flow model researcher` prints, if it prints one (otherwise the agent's own model). Pass it the products and focus from the request; with no products it
   takes them from `## Similar products` in BRIEF.md. If there are none there either, ask me which products
   to compare with and stop.
3. Show me the new suggestions as a table (id, kind, suggestion, our feature, evidence) and ask me to decide
   each: take, change (how), or skip (why). I may decide only some now.
4. Write each decision on the indented `Decision:` line under its suggestion in shared-specs/REFERENCES.md,
   in my words (e.g. `   Decision: skip - too grindy for 5-minute sessions`). Then run `flow ticket questions`
   so OPEN-QUESTIONS.md lists the ones still open.
5. For each take or change: propose the exact BRIEF.md edit it needs (Features rows, core loop, non-goals)
   and apply the ones I approve. Then tell me to run `/flow:refresh "references R1, R3"`, which updates
   GDD.md, ECONOMY.md, the data file and todo tickets. Never write undecided suggestions into any doc.
