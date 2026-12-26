---
description: Add, change or remove game content (heroes, items, buildings...) in the game data file and ECONOMY.md
argument-hint: "<kind> <what to do>, e.g. items 15 new weapons for the mid game"
---
Read `${CLAUDE_PLUGIN_ROOT}/roles/designer.md` and act as the designer. Content request: $ARGUMENTS

1. Read `shared-specs/ECONOMY.md`, the relevant parts of `GDD.md`, and the stack rules' Data section
   (`flow stack rules`): the game data file, its schema, and the code folders to search for references.
2. Check the request fits what exists:
   - Schema: if the schema has no place for this kind of content or a field it needs, stop. List the
     missing fields and suggest a ticket (the architect adds them in `/flow:spec`). Never invent fields.
   - Behavior: plain new data (stats, costs, timers) works without code. Content that needs a mechanic the
     rules in the code don't have yet (a new skill effect, a new building function) needs a ticket: list it.
3. Propose the change as a table, without writing anything yet:
   - add: the new rows, with ids in lowercase snake_case
   - change: before and after for every changed value
   - remove: the rows to remove, plus everything that references their ids (other content in the data file,
     open tickets, and code or tests: search the code folders the Data section lists)
   Add a short balance check: compare with existing content of the same tier or rarity, the progression
   (which milestone, which player stage), and costs and timers against the ECONOMY.md formulas.
4. Wait for my edits or OK. Iterate on the table until I approve it.
5. If a removal or rename is referenced in code or tests, stop: do not edit code. List what would break
   and suggest a ticket.
6. After my OK: write the change to the data file and the matching tables in `ECONOMY.md` together.
   Never reuse the id of removed content. Then run `flow verify data` (regenerates and copies derived files,
   then parses and validates the data). Fix data errors until green.
7. Summarize what changed and propose a commit message. Do not commit.
