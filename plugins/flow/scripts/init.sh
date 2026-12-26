#!/usr/bin/env bash
# Sets up the current git repo for the flow workflow (flow init). Only adds missing files; never overwrites.
# Usage: flow init <game|app> [--stack <name>]... [--ext <name>]... [--marketplace <owner/repo>]
#   --stack        a stack plugin to use; repeat for several (e.g. --stack flutter --stack supabase)
#   --ext          an extension plugin to use; repeat for several
#   --marketplace  GitHub repo of the flowshop marketplace, written to .claude/settings.json so teammates
#                  are offered the plugins when they open the project
set -euo pipefail

SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TYPE=""
STACKS=""
EXTS=""
MARKET=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --stack) STACKS="${STACKS:+$STACKS }${2:?--stack needs a name}"; shift 2 ;;
    --ext) EXTS="${EXTS:+$EXTS }${2:?--ext needs a name}"; shift 2 ;;
    --marketplace) MARKET="${2:?--marketplace needs owner/repo}"; shift 2 ;;
    -h|--help) echo "Usage: flow init <game|app> [--stack <name>]... [--ext <name>]... [--marketplace <owner/repo>]"; exit 0 ;;
    -*) echo "Unknown option: $1" >&2; exit 1 ;;
    *) [[ -z $TYPE ]] || { echo "Usage: flow init <game|app> [--stack <name>]... [--ext <name>]... [--marketplace <owner/repo>]" >&2; exit 1; }
       TYPE="$1"; shift ;;
  esac
done
case "$TYPE" in
  game|app) ;;
  "") echo "Usage: flow init <game|app> [--stack <name>]... [--ext <name>]... [--marketplace <owner/repo>]" >&2; exit 1 ;;
  *) echo "Product type '$TYPE' is not available (available: game, app)." >&2; exit 1 ;;
esac

ROOT="${FLOW_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || true)}"
if [[ -z $ROOT ]]; then
  git init -q
  ROOT="$PWD"
  echo "  git init in $ROOT"
fi
cd "$ROOT"

# seed_tree <dir>: copy every file of a template tree that does not exist yet.
seed_tree() {
  (cd "$1" && find . -type f) | sed 's|^\./||' | while IFS= read -r f; do
    if [[ -e $f ]]; then
      echo "  keep   $f"
    else
      mkdir -p "$(dirname "$f")"
      cp "$1/$f" "$f"
      echo "  seed   $f"
    fi
  done
}

echo "Project files:"
seed_tree "$SELF/templates/common"
seed_tree "$SELF/templates/$TYPE"

mkdir -p .flow
if [[ -f .flow/config ]]; then
  echo "  keep   .flow/config"
else
  printf 'type=%s\nstacks=%s\nextensions=%s\nmin.flow=%s\n' "$TYPE" "$STACKS" "$EXTS" \
    "$(sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$SELF/.claude-plugin/plugin.json")" >.flow/config
  if [[ -n $MARKET ]]; then echo "upstream=$MARKET" >>.flow/config; fi
  echo "# Optional: replace a verify step with the project's own command, e.g. flutter.test=make test" >>.flow/config
  echo "  seed   .flow/config"
fi

# This marketplace's plugins only: one from elsewhere is enabled under the name of its own marketplace.
STACK_PLUGIN=""
STACK_ALLOW=""
ELSEWHERE=""
for s in $([[ -z $STACKS ]] || bash "$SELF/scripts/stack.sh" plugins $STACKS); do
  if [[ -n $(bash "$SELF/scripts/stack.sh" bundled "$s") ]]; then STACK_PLUGIN="$STACK_PLUGIN,
    \"flow-$s@flowshop\": true"
  else ELSEWHERE="$ELSEWHERE flow-$s"; fi
  STACK_ALLOW="$STACK_ALLOW
      \"Bash(flow-stack-$s:*)\","
done
# The extensions' plugins, and the permission rules they ask for ("allow <rule>" / "ask <rule>" lines). One that is
# not enabled in this session gets its rules from flow upgrade later.
EXT_ASK=""
for e in $EXTS; do
  if [[ -n $(bash "$SELF/scripts/ext.sh" bundled "$e") ]]; then STACK_PLUGIN="$STACK_PLUGIN,
    \"flow-$e@flowshop\": true"
  else ELSEWHERE="$ELSEWHERE flow-$e"; fi
  command -v "flow-ext-$e" >/dev/null 2>&1 || continue
  while read -r kind rule; do
    case "$kind" in
      allow) STACK_ALLOW="$STACK_ALLOW
      \"$rule\"," ;;
      ask) EXT_ASK="$EXT_ASK,
      \"$rule\"" ;;
    esac
  done < <("flow-ext-$e" permissions 2>/dev/null)
done
MARKET_BLOCK=""
if [[ -n $MARKET ]]; then MARKET_BLOCK="
  \"extraKnownMarketplaces\": {
    \"flowshop\": { \"source\": { \"source\": \"github\", \"repo\": \"$MARKET\" } }
  },"; fi
if [[ -f .claude/settings.json ]]; then
  echo "  keep   .claude/settings.json (flow upgrade adds the plugins, permissions and model flow needs)"
else
  mkdir -p .claude
  cat >.claude/settings.json <<JSON
{
  "model": "sonnet",$MARKET_BLOCK
  "enabledPlugins": {
    "flow@flowshop": true$STACK_PLUGIN
  },
  "permissions": {
    "allow": [
      "Bash(flow ticket:*)",
      "Bash(flow review:*)",
      "Bash(flow doctor:*)",
      "Bash(flow verify:*)",
      "Bash(flow stack:*)",
      "Bash(flow health:*)",
      "Bash(flow ext:*)",
      "Bash(flow guide:*)",
      "Bash(flow model:*)",
      "Bash(flow usage:*)",$STACK_ALLOW
      "Bash(gh issue view:*)",
      "Bash(gh issue list:*)",
      "Bash(git status:*)",
      "Bash(git diff:*)",
      "Bash(git log:*)",
      "Bash(git switch:*)",
      "Bash(git branch:*)",
      "WebSearch"
    ],
    "ask": [
      "Bash(flow ticket approve:*)",
      "Bash(flow upstream:*)",
      "Bash(flow ext add:*)"$EXT_ASK
    ],
    "deny": [
      "Read(./.env)"
    ]
  }
}
JSON
  echo "  seed   .claude/settings.json"
fi
for p in $ELSEWHERE; do
  echo "  note   $p is not in the flowshop marketplace: to offer it to teammates, add \"$p@<its marketplace>\": true to"
  echo "         enabledPlugins in .claude/settings.json, and that marketplace to extraKnownMarketplaces"
done

touch .gitignore
for line in ".env" ".claude/settings.local.json" ".ticket-drafts/" "shared-specs/STATUS.md" \
  "shared-specs/OPEN-QUESTIONS.md"; do
  grep -qxF -- "$line" .gitignore || echo "$line" >>.gitignore
done
touch .gitattributes
# "* text=auto" only for new repos: in an existing one it would renormalize files committed with CRLF
textauto="* text=auto"
git rev-parse -q --verify HEAD >/dev/null 2>&1 && textauto=""
for line in ${textauto:+"$textauto"} "*.sh text eol=lf" "*.cmd text eol=crlf" "*.ps1 text eol=crlf" \
  "*.png binary" "*.jpg binary"; do
  grep -qxF -- "$line" .gitattributes || echo "$line" >>.gitattributes
done

for s in $STACKS; do
  echo
  echo "Stack files ($s):"
  if command -v "flow-stack-$s" >/dev/null 2>&1; then
    "flow-stack-$s" init
  elif [[ -z $(bash "$SELF/scripts/stack.sh" plugins "$s") ]]; then
    echo "  No flow-$s plugin: flow verify runs the project's own commands. Add them to .flow/config:"
    echo "    $s.check=<lint, typecheck or compile>   $s.test=<tests>   $s.build=<build>"
    if [[ $TYPE == game ]]; then echo "    $s.data=<checks of the game data and logic tests>"; fi
  else
    echo "  The flow-$s plugin is not enabled in this session. Install it (claude plugin install flow-$s@flowshop),"
    echo "  restart claude, then run: flow stack init"
  fi
done

if [[ -n $EXTS ]]; then
  have=$(bash "$SELF/scripts/ext.sh" list | paste -sd' ' -)
  bash "$SELF/scripts/ext.sh" init
  for e in $EXTS; do  # .flow/config may be an older one that was kept
    if [[ " $have " != *" $e "* ]]; then
      echo
      echo "NOT added: the $e extension (.flow/config was there already and is kept). Run: flow ext add $e"
    fi
  done
fi

cat <<NEXT

Next steps:
  1. /flow:brief          the lead fills in shared-specs/BRIEF.md (interview, or from a document)
  2. GitHub: gh auth login; git add -A && git commit -m "Set up flow"; gh repo create <name> --private --source . --push
     then: flow ticket init   (labels and milestones from BRIEF.md)
  3. /flow:kickoff        design docs; then /flow:plan M1 creates the first tickets
  Teammates: see ONBOARDING.md.
NEXT
