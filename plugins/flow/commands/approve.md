---
description: Lead only - approve a ticket's spec so it can be implemented (spec -> ready)
argument-hint: <issue number>
---
The lead approves the spec of ticket #$ARGUMENTS.

1. Run `flow ticket show $ARGUMENTS` and show me the `## Spec` section in short (5-10 lines) and its
   `### Open questions`.
2. If open questions remain, stop: they must be answered (`/flow:answer $ARGUMENTS spec ...`) and the spec
   updated (`/flow:spec $ARGUMENTS`) first.
3. Otherwise run `flow ticket approve $ARGUMENTS`. It checks that I am the repo's admin or maintainer.
   Never run this command except through this /flow:approve request from me.
