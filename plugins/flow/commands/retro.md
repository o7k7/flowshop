---
description: Process retrospective - metrics and feedback notes become proposed workflow changes
allowed-tools: Bash(flow ticket:*)
---
## Metrics (closed tickets)
!`flow ticket metrics`

## Feedback since the last retro
!`flow ticket retro-notes`

Read `shared-specs/PROCESS.md` (earlier retros) first.

1. Find patterns: things that happened at least twice, or once with a big cost (spec gaps, review false
   positives, rework, slow or token-heavy steps, tool or setup failures, unclear design docs). For token
   use, run `flow usage --by ticket --since <date of the last retro>` (sessions on this machine only):
   compare the cost per ticket with the last retro's, and name the runs, subagents or counts (images,
   verify output, ticket show) that stand out.
2. Propose at most 5 changes, ranked by impact. Each: the problem with evidence (ticket numbers), the
   smallest fix as a diff to the project's CLAUDE.md or ONBOARDING.md. A fix to the flow plugin itself (its
   commands, agents, rules or scripts) is written up as an "upstream" proposal for the flowshop repo (public issues),
   and how the next retro can tell whether it worked. Don't repeat a change PROCESS.md says was rejected
   unless there is new evidence. Mark changes that belong in the shared flow plugin as "upstream".
3. Wait for my decision on each proposal. Apply only the approved ones.
4. For each approved upstream change: write it to `.ticket-drafts/upstream-<n>.md` (problem, evidence,
   proposed change; the issue is public, so no project name, code, data or customers) and file it with `flow upstream "<title>" --file .ticket-drafts/upstream-<n>.md`.
   Never file one I did not approve.
5. Append to `shared-specs/PROCESS.md` a section `## <today's date> retro` with: metrics summary, applied
   changes, filed upstream issues (links), rejected changes and why, what to watch next time.
6. Propose a commit message. Do not commit.
