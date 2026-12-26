---
description: The board by milestone - progress of every milestone, or one milestone's tickets by state, its unplanned features and what is next
argument-hint: "[M1]"
allowed-tools: Bash(flow ticket:*)
---
Run `flow ticket milestone $ARGUMENTS` and show its output as it is, in a code block. No commentary, except:
if it lists features with no ticket yet, end with one line suggesting `/flow:plan <milestone>`.
