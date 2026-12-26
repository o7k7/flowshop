# Onboarding

Everything a developer needs, once and then every day. The workflow is the **flow** Claude Code plugin
plus a stack plugin (see `.flow/config`); `/flow:doctor` checks your machine at any time.

## 1. Accounts (each dev has their own; never share)
- **Claude Pro** (claude.ai): runs Claude Code and every AI role. No API key.
- **GitHub account** with write access to this repo: tickets are GitHub Issues.
- Accounts the stack needs (see the stack section below).

## 2. Install (once per machine)
1. git, python3, the [GitHub CLI](https://cli.github.com) (`gh`) and
   [Claude Code](https://code.claude.com/docs/en/setup).
2. The tools of each stack in `stacks=` of `.flow/config` (see the stack section below).
3. The plugins: flow, and `flow-<stack>` for each stack that has one (supabase, flutter, web):
```bash
claude plugin marketplace add o7k7/flowshop
claude plugin install flow@flowshop
claude plugin install flow-<stack>@flowshop
```
Then clone this repo. Opening it in Claude Code enables the plugins listed in `.claude/settings.json`.

## 3. Log in (once per machine)
```bash
gh auth login                 # GitHub
claude                        # then /login with your Claude Pro account; /status must show Pro
```
Do not set `ANTHROPIC_API_KEY`: it switches Claude Code to paid API billing.

## 4. Check
Start `claude` in this repo: the setup check runs automatically and Claude walks you through anything
missing. `/flow:doctor` runs the full check.

## Roles
| Who | Does |
|---|---|
| **Lead** (repo admin or maintainer; one person) | owns `shared-specs/BRIEF.md` and the design (`/flow:brief`, `/flow:kickoff`, `/flow:plan`, `/flow:refresh`, `/flow:content`), approves specs (`/flow:approve N`), runs `/flow:retro` |
| **Devs** (repo write access) | `/flow:spec`, `/flow:implement`, PRs, feedback notes |

On a solo project you are both. Only the lead can approve specs: approval checks the repo permission.
A lead who does not want to review specs sets `spec.approval=auto` in `.flow/config`: a spec without open
questions is then approved when it is written, and `/flow:loop` writes the specs too.

## Daily flow
1. `git switch main && git pull`
2. `claude` -> `/flow:board`: who works on what, next ticket to spec and to implement.
3. Ticket in `todo`: `/flow:spec N`, then ask the lead to review it on the issue (`/flow:approve N`;
   with `spec.approval=auto` it goes to `ready` by itself when it has no open questions).
4. Ticket in `ready`: `/flow:implement N`. It claims the ticket, codes on `story/N-...`, tests
   (`flow verify`), gets the review, commits and pushes, then hands you screenshots and the PR command.
5. Optionally check the look and feel yourself, open the PR (`Closes #N`), merge = ticket done.
6. `/clear` before the next ticket (saves your Claude Pro quota).

## Open questions
Every unanswered question is listed in `shared-specs/OPEN-QUESTIONS.md`. Answer with
`/flow:answer N spec ...` or `/flow:answer N Q1 ...`; brief questions on indented lines below them in BRIEF.md.

## Feedback
`/flow:implement` posts a retro note per ticket; anyone can ask Claude to add one ("add a retro note: ...").
The lead's `/flow:retro` turns them into proposed changes (`shared-specs/PROCESS.md`).

## Rules
- Never work on a ticket assigned to someone else; never approve your own spec.
- One ticket per branch and per PR.
- `shared-specs/STATUS.md` and `OPEN-QUESTIONS.md` are generated on your machine from GitHub Issues (not in
  git); `/flow:board` refreshes them.
