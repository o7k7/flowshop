---
description: Re-sync design docs and todo tickets after BRIEF.md or playtest changes
argument-hint: "<what changed>"
model: opus
---
Read `${CLAUDE_PLUGIN_ROOT}/roles/designer.md` and act as the designer. Something changed: $ARGUMENTS

1. Run `flow ticket sync` and `flow ticket list`, then read shared-specs/BRIEF.md, STATUS.md, GDD.md,
   ECONOMY.md, the game data file (stack rules' Data section) and REFERENCES.md if it exists (decided
   take/change suggestions not yet in GDD.md count as changes).
2. Update GDD.md, ECONOMY.md and the game data file to match. Show a short summary of what changed.
3. List tickets that no longer match: todo ones you may update (`flow ticket section`);
   for any other status only report what should change, do not edit them.
4. Propose new tickets if needed (plan first, wait for my OK). For new and changed tickets, list every
   number that disagrees with ECONOMY.md, GDD.md or the data file instead of writing it.
