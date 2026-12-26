---
description: The next ticket to spec (milestone order, dependencies respected), with its goal - and spec it on request
argument-hint: "[M1]"
allowed-tools: Bash(flow ticket:*)
---
Next ticket to spec. Milestone (optional): $ARGUMENTS

1. Run `flow ticket next spec $ARGUMENTS`. The first line is the next ticket; the "then:" lines are the
   alternatives. If it says none, show why (todo tickets waiting for dependencies, or nothing left in this
   milestone) and suggest `/flow:milestone $ARGUMENTS`; stop.
2. Run `flow ticket show <N>` for the next ticket and show: number, title, feature, milestone, dependencies,
   its Goal and Acceptance Criteria (nothing else from the body), and the alternatives in one line each.
3. Ask: spec #N now, pick another one, or leave it. If I say spec it (or name another number), follow
   `${CLAUDE_PLUGIN_ROOT}/commands/spec.md` for that ticket number, step by step.
