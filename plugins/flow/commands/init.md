---
description: Set up this git repo for the flow workflow (docs, project config, plugin settings)
argument-hint: "<game|app> --stack <name> [--stack <name>] [--ext <name>]"
---
Set up this repository for the flow workflow: $ARGUMENTS

1. If no product type is given, ask: game or app. If no stacks are given, ask which ones
   (enabled stack plugins: `compgen -c flow-stack-`), e.g. web, or a frontend plus a backend. If
   `flow ext available` lists an extension plugin I did not name, ask whether this project uses it.
2. Run `flow init <type> --stack <a> [--stack <b>] [--ext <name>]`. It only adds missing files and never overwrites.
3. Show me the summary and the next steps it prints: /flow:brief, GitHub repo and `flow ticket init`,
   the stack's own steps, then /flow:kickoff.
