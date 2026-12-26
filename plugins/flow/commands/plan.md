---
description: Plan tickets for a milestone and create them as GitHub issues after the lead's OK
argument-hint: <milestone, e.g. M1>
model: opus
---
Read `${CLAUDE_PLUGIN_ROOT}/roles/designer.md` and act as the designer. Plan tickets for milestone $ARGUMENTS.

1. Run `flow ticket sync` and `flow ticket list`, then read shared-specs/BRIEF.md, STATUS.md, GDD.md
   and ECONOMY.md (an app: PRODUCT.md), and SCREENS.md and LOOK.md if they exist. Features in milestone M0
   shipped before flow: plan nothing for them.
2. Cover every feature of that milestone that is "not planned" or only partly planned. A screen of SCREENS.md
   for one of its features is part of it: a ticket (or a part of one) whose criteria name the screen id and what
   its Shows line lists, its UI test's screenshot compared with the screen's concept image.
   Do not duplicate existing tickets. Keep each milestone within the stack's Phases (`flow stack rules`).
3. Print the plan as a table: title, feature, deps, one-line goal. Below it, list every number in the
   planned goals and criteria that disagrees with ECONOMY.md, GDD.md or the data file (never write a
   conflicting number into a ticket; the architect would build on it). Wait for my OK.
4. After OK, create the tickets in dependency order as described in the designer role
   (draft file, then `flow ticket new` with --feature, --body-file and deps).
