# Flowshop

A ticket workflow for [Claude Code](https://code.claude.com/docs/en/overview), on your own GitHub Issues. Claude writes a
spec, you approve it, Claude builds it on a branch, runs your tests, gets it reviewed by a second Claude that has not seen
the work, and pushes. Then it takes the next ticket, also while you are away.

- **Nothing is built before you agree.** Each ticket gets a spec with its rules, files, tests and open questions. It
  waits until you approve it, unless you turn that off (`spec.approval=auto`).
- **Questions are tracked, not guessed.** What a spec or a build leaves open is asked on the ticket and listed in one
  file. You answer once, and later tickets follow it.
- **Done means tested.** In an unattended run a ticket counts as done only when your own check and test commands pass
  and every acceptance criterion is ticked. A reviewer with a fresh context reads the change against the spec.
- **It can run without you.** `/flow:loop` works through approved tickets one by one, each in a new session. A ticket
  that needs you is set aside with its question, and the run goes on.
- **Your repo, your plan.** Tickets are GitHub Issues, code stays in your checkout, and it runs on your Claude login. No
  API key and no server.

## Install

You need git, python3, the [GitHub CLI](https://cli.github.com) (`gh auth login`) and
[Claude Code](https://code.claude.com/docs/en/setup) with a paid Claude plan. macOS and Linux; on Windows the scripts are
written for Git Bash but are not tested there yet.

```bash
claude plugin marketplace add o7k7/flowshop
claude plugin install flow@flowshop
```

Restart Claude Code afterwards. For these stacks there is a plugin with ready checks, tests and builds, installed the
same way:

| Plugin | For |
|---|---|
| `flow-web@flowshop` | JavaScript and TypeScript: npm checks and tests, browser tests with screenshots, Capacitor app builds |
| `flow-supabase@flowshop` | Supabase: migrations and edge functions tested on the local stack, and a guard that stops Claude from changing the hosted project |
| `flow-flutter@flowshop` | Flutter: analyze, format, tests with screenshots from widget tests, debug builds |

Any other language works without a plugin: you name your own commands (see below).

## Try it on a small project

In a git repo that is on GitHub, start `claude` and run:

```text
/flow:init app --stack web          # or your own stack name, e.g. --stack api
/flow:brief                         # Claude asks what you are building
/flow:kickoff                       # brief -> design docs, with its open questions
/flow:plan M1                       # the first milestone as tickets, created after your OK
/flow:spec 1                        # the spec for ticket 1
/flow:approve 1                     # you agree
/flow:implement 1                   # branch, code, tests, review, push
```

For a repo with code in it, `/flow:adopt` finds your commands and writes the docs from what exists. `/flow:board` shows
where everything stands, and `/flow:doctor` checks your setup.

**Your own commands.** Without a stack plugin, name them in `.flow/config`:

```text
stacks=api
api.check=make lint
api.test=make test
api.build=make build
```

## Leave it running

```text
/flow:loop M1 --max 5
```

This takes up to five approved tickets, each in a fresh session. You get a report at the end: what is ready to merge,
what waits for your answer, what each ticket cost. It stops at your usage limit, or waits for the reset with `--wait`.

Before you leave it alone, know what it may do:
- Sessions may edit files in the checkout and run the workflow's own commands and those your stack, `.flow/config` or your
  Claude Code settings allow. Anything else they ask for is denied.
- It pushes ticket branches. It never pushes your default branch, and it merges a pull request only if you set
  `loop.merge=`.
- It is not a sandbox: your test commands run on your machine, with your access. Run it in a container or a separate
  account when that matters.
- It uses your Claude plan's limits. `flow usage` shows what each ticket took.

## More

- [Guide](docs/GUIDE.md): every command, the unattended loop, cost, how to write a stack plugin or an extension
- [Contributing](CONTRIBUTING.md)

MIT license. Flowshop is an independent project and is not made or endorsed by Anthropic.
