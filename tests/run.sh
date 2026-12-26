#!/usr/bin/env bash
# flowshop test suite. Runs in a temp folder with a fake gh (issues in a JSON file) and fake
# supabase, deno and docker; never touches real GitHub or your Claude Code setup.
# Needs: bash, git, python3, jq, node. Optional: Flutter, and claude for `claude plugin validate`; those tests are
# skipped without them.
# Usage: tests/run.sh          KEEP=1 tests/run.sh   keeps the temp folder for inspection
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FLOW="$REPO/plugins/flow"
STACK="$REPO/tests/fakes/flow-demo"
SSTACK="$REPO/plugins/flow-supabase"
FSTACK="$REPO/plugins/flow-flutter"
WSTACK="$REPO/plugins/flow-web"
WORK="$(mktemp -d)"
if [[ -z ${KEEP:-} ]]; then trap 'rm -rf "$WORK"' EXIT
else echo "work dir: $WORK"; fi

mkdir -p "$WORK/bin"
cp "$REPO/tests/fakes/gh" "$WORK/bin/gh"
chmod +x "$WORK/bin/gh"
# depend on an editor running on this machine.
export PATH="$FLOW/bin:$STACK/bin:$SSTACK/bin:$FSTACK/bin:$WSTACK/bin:$WORK/bin:$PATH"
export FAKE_GH_STATE="$WORK/gh.json"
export FLOW_QUESTIONS_ISSUE=false  # the shared questions issue has its own tests; keeps ticket numbers stable
# The fake sessions and tests sleep for 37.<this run>, 38.<this run>, 15.<this run> seconds, so the checks that
# none is left running (pgrep) never see another run's (two suites at once on one machine).
export SLEEP_TAG="$$"
export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1
export GIT_CONFIG_GLOBAL="$WORK/gitconfig"
git config --global user.name "Test Dev"
git config --global user.email "test@example.com"
git config --global init.defaultBranch main

PASS=0 FAIL=0 SKIP=0
ok() { PASS=$((PASS + 1)); printf '  ok    %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$1"; if [[ -n ${2:-} ]]; then printf '%s\n' "$2" | sed 's/^/        | /' | head -n 15; fi; }
skip() { SKIP=$((SKIP + 1)); printf '  skip  %s\n' "$1"; }
group() { echo; echo "== $1"; }

# expect_rc <desc> <rc> <cmd...>
expect_rc() {
  local desc="$1" want="$2" out rc
  shift 2
  out=$("$@" 2>&1); rc=$?
  if [[ $rc == "$want" ]]; then ok "$desc"; else bad "$desc (exit $rc, wanted $want)" "$out"; fi
}
# expect_out <desc> <regex> <cmd...>: command succeeds and its output matches
expect_out() {
  local desc="$1" re="$2" out rc
  shift 2
  out=$("$@" 2>&1); rc=$?
  if [[ $rc == 0 ]] && grep -qE -- "$re" <<<"$out"; then ok "$desc"; else bad "$desc (exit $rc, wanted /$re/)" "$out"; fi
}
# expect_in <desc> <regex> <cmd...>: output matches (any exit code)
expect_in() {
  local desc="$1" re="$2" out
  shift 2
  out=$("$@" 2>&1)
  if grep -qE -- "$re" <<<"$out"; then ok "$desc"; else bad "$desc (wanted /$re/)" "$out"; fi
}
# expect_not <desc> <regex> <cmd...>: output does not match (any exit code)
expect_not() {
  local desc="$1" re="$2" out
  shift 2
  out=$("$@" 2>&1)
  if grep -qE -- "$re" <<<"$out"; then bad "$desc (unexpected /$re/)" "$out"; else ok "$desc"; fi
}
have() { command -v "$1" >/dev/null 2>&1; }
# sedi <expression> <file>: sed in place with GNU and macOS sed alike (macOS takes the word after -i as a suffix).
sedi() { sed -i.sedi "$1" "$2" && rm -f "$2.sedi"; }

# --------------------------------------------------------------------------------------------------
group "Static checks"
for f in "$FLOW"/bin/* "$SSTACK"/bin/* "$FLOW"/scripts/*.sh \
  "$SSTACK"/scripts/*.sh "$FSTACK"/bin/* "$FSTACK"/scripts/*.sh "$WSTACK"/bin/* "$WSTACK"/scripts/*.sh "$REPO"/tests/fakes/supabase \
  "$REPO"/tests/fakes/deno "$REPO"/tests/fakes/docker "$REPO"/tests/fakes/psql \
 ; do
  expect_rc "bash -n ${f#$REPO/}" 0 bash -n "$f"
done
for f in "$REPO/.claude-plugin/marketplace.json" "$FLOW/.claude-plugin/plugin.json" \
  "$FLOW/hooks/hooks.json" \
  \
  "$SSTACK/.claude-plugin/plugin.json" "$SSTACK/hooks/hooks.json" "$FSTACK/.claude-plugin/plugin.json" "$FSTACK/hooks/hooks.json" "$WSTACK/.claude-plugin/plugin.json" "$WSTACK/hooks/hooks.json"; do
  expect_rc "valid JSON ${f#$REPO/}" 0 python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$f"
done
for f in "$FLOW/rules/core.md" "$SSTACK/rules/stack.md" "$FSTACK/rules/stack.md" "$WSTACK/rules/stack.md"; do
  n=$(wc -c <"$f")
  if (( n < 6500 )); then ok "${f#$REPO/} is $n chars (< 6500, leaves room under the 10k hook cap)"; else bad "${f#$REPO/} is $n chars"; fi
done
GNU_SED_I="sed( -[A-Za-z]+)* -[A-Za-z]*i +['\"\$-]"  # no suffix: macOS sed takes the expression as one and edits nothing
expect_rc "plugin scripts and tests have no GNU-only sed -i (#51; the tests use sedi)" 1 grep -rnE "$GNU_SED_I" "$REPO"/plugins/*/scripts \
  "$REPO"/plugins/*/bin "$REPO"/tests
expect_not "no project-specific content in the core plugin" '4X|[Ss]urvival|[Ff]urnace|LocalServer' \
  grep -rn --include=*.md -e 4X -e urvival -e urnace -e LocalServer "$FLOW"
expect_out "architect takes numbers from the data" 'never from memory' cat "$FLOW/agents/architect.md"
expect_out "architect checks the spec against the docs" 'Check the draft before saving' cat "$FLOW/agents/architect.md"
expect_out "spec works on the ticket branch" 'flow ticket branch' cat "$FLOW/commands/spec.md"
expect_out "/flow:loop passes --only on, and names what it does not take" 'Not taken of --only' cat "$FLOW/commands/loop.md"
expect_out "implement uses the ticket branch" 'flow ticket branch' cat "$FLOW/commands/implement.md"
expect_out "implement tags lead points in retro notes" '- Lead: ' cat "$FLOW/commands/implement.md"
expect_out "rules say write files with Write/Edit" 'Write and Edit tools' cat "$FLOW/rules/core.md"
expect_out "implement pushes with flow ticket push" 'flow ticket push' cat "$FLOW/commands/implement.md"
expect_out "implement stops on a merge conflict flow ticket branch reports (#34)" 'If it says the merge\s+conflicts, it undid it: stop and tell me the parts it lists' bash -c 'tr "\n" " " <"$0/commands/implement.md"' "$FLOW"
expect_out "...and so does spec" 'if it\s+says the merge conflicts, stop and tell me the parts it lists' bash -c 'tr "\n" " " <"$0/commands/spec.md"' "$FLOW"
expect_out "retro files approved upstream items" 'flow upstream' cat "$FLOW/commands/retro.md"
expect_out "architect checks must-fail cases against the check order" 'earlier check' cat "$FLOW/agents/architect.md"
expect_out "architect sizes the spec to the ticket: at most 40 lines for a small one, as flow ticket section checks" 'Write at most 40 lines, the first one `Size: small \(' cat "$FLOW/agents/architect.md"
expect_out "...with the same number in the check" '^SMALL_SPEC_LINES=40$' cat "$FLOW/scripts/ticket.sh"
expect_out "...and never drops a rule or a question to stay short" 'Never drop a rule or a question to stay short' cat "$FLOW/agents/architect.md"
expect_out "architect marks where the spec depends on an open question" 'write `\(open question <k>\)` in place of the value' cat "$FLOW/agents/architect.md"
expect_out "...and never renumbers the questions (an answer's number always means the same one)" 'Never renumber them' cat "$FLOW/agents/architect.md"
expect_out "architect lists what the machine needs, in the forms flow loop checks (#45)" '`- service: postgres \(127\.0\.0\.1:5432\)`' cat "$FLOW/agents/architect.md"
expect_out "...and marks questions no rule or number depends on, with a recommendation" '^   - Mark a question `\[no rule or number\]`' cat "$FLOW/agents/architect.md"
expect_rc "prereqs.py compiles" 0 python3 -c 'import ast, sys; ast.parse(open(sys.argv[1]).read())' "$FLOW/scripts/prereqs.py"
expect_out "architect applies answers instead of writing the spec again" '^## Applying answers$' cat "$FLOW/agents/architect.md"
expect_out "...continued with its context, or fresh in apply mode" '^- \*\*Apply mode\*\* \(a fresh run: the prompt starts with "Apply mode for #N"\)' cat "$FLOW/agents/architect.md"
expect_out "...apply mode starts from an unsaved draft, else the issue's spec" 'flow ticket section <N> Spec --out \.ticket-drafts/<N>-spec\.md' cat "$FLOW/agents/architect.md"
expect_out "...reads every answers comment, the latest per question winning" 'every "Answers to spec questions" comment, the latest answer to a' cat "$FLOW/agents/architect.md"
expect_out "...checks what changed since the spec was written" 'read its "Since the spec was written" part' cat "$FLOW/agents/architect.md"
expect_out "...and recomputes with the calculation script" 'run the spec.s calculation script in `\.ticket-drafts/` again' cat "$FLOW/agents/architect.md"
expect_out "architect names new protobuf fields without tag numbers (#34)" 'with their types, never their tag numbers' cat "$FLOW/agents/architect.md"
expect_out "...tags on the ticket's branch are provisional until it is merged" 'provisional until it is merged' cat "$FLOW/agents/architect.md"
expect_out "/flow:spec continues the same architect with the lead's answers" 'continue that same agent \(SendMessage to its agent id\)' cat "$FLOW/commands/spec.md"
expect_out "...else apply mode" '"Apply mode for #\$ARGUMENTS"' cat "$FLOW/commands/spec.md"
expect_out "researcher answers several questions in one run" 'it gives numbered questions \(at most 5\)' cat "$FLOW/agents/researcher.md"
expect_out "plan lists number conflicts with the docs" 'disagrees with ECONOMY.md' cat "$FLOW/commands/plan.md"
expect_out "researcher agent runs on Sonnet" '^model: sonnet$' cat "$FLOW/agents/researcher.md"
expect_out "researcher agent can search the web" '^tools: WebSearch, WebFetch' cat "$FLOW/agents/researcher.md"
expect_out "researcher takes mechanics only" 'Never suggest using a product.s names, characters' cat "$FLOW/agents/researcher.md"
expect_out "kickoff researches similar products first" 'flow:researcher' cat "$FLOW/commands/kickoff.md"
expect_rc "guard.py compiles" 0 python3 -c 'import ast, sys; ast.parse(open(sys.argv[1]).read())' "$SSTACK/scripts/guard.py"
expect_out "the guard hook watches Bash and Supabase MCP tools" 'Bash\|mcp__' cat "$SSTACK/hooks/hooks.json"
expect_rc "browser helper parses" 0 node --check "$WSTACK/templates/tests/flow/browser.mjs"
expect_out "/flow:plan makes a ticket per screen" 'A screen of SCREENS\.md' cat "$FLOW/commands/plan.md"
expect_out "the architect builds a screen to its concept and LOOK.md" 'A screen of SCREENS\.md is the target' cat "$FLOW/agents/architect.md"
expect_out "auditor runs on Opus" '^model: opus$' cat "$FLOW/agents/auditor.md"
expect_out "auditor is read-only apart from HEALTH.md (no Bash)" '^tools: Read, Grep, Glob, Write$' cat "$FLOW/agents/auditor.md"
expect_out "health command uses the auditor" 'flow:auditor' cat "$FLOW/commands/health.md"
expect_not "brief template has no generated Status block" 'STATUS:BEGIN' cat "$FLOW/templates/game/shared-specs/BRIEF.md"
expect_out "brief template has a Similar products section" '^## Similar products$' cat "$FLOW/templates/game/shared-specs/BRIEF.md"

# --------------------------------------------------------------------------------------------------
group "flow init"
P="$WORK/game"
mkdir -p "$P" && cd "$P" && git init -q
expect_out "init creates the project" 'seed   \.flow/config' flow init game --stack demo --marketplace acme/flowshop
for f in CLAUDE.md ONBOARDING.md .flow/config .claude/settings.json shared-specs/BRIEF.md shared-specs/GDD.md \
  shared-specs/ECONOMY.md shared-specs/PROCESS.md shared-specs/proto/game.proto shared-specs/data/balance.json sim/Runtime/LocalServer.cs; do
  if [[ -f $f ]]; then ok "created $f"; else bad "missing $f"; fi
done
expect_out ".flow/config names type and stacks" '^stacks=demo$' cat .flow/config
expect_out ".flow/config pins the minimum flow version" "^min\.flow=$(flow version)$" cat .flow/config
expect_out ".flow/config pins the minimum flow-demo version" "^min\.flow-demo=$(flow-stack-demo version)$" cat .flow/config
expect_out ".flow/config names the upstream repo" '^upstream=acme/flowshop$' cat .flow/config
expect_rc "settings.json is valid JSON enabling the plugins" 0 python3 -c '
import json; d = json.load(open(".claude/settings.json"))
assert d["enabledPlugins"] == {"flow@flowshop": True}
assert d["extraKnownMarketplaces"]["flowshop"]["source"]["repo"] == "acme/flowshop"
assert "Bash(flow ticket approve:*)" in d["permissions"]["ask"]
assert "Bash(flow upstream:*)" in d["permissions"]["ask"]
assert "WebSearch" in d["permissions"]["allow"]
assert "Bash(flow health:*)" in d["permissions"]["allow"]
assert "Bash(flow-stack-demo:*)" in d["permissions"]["allow"]'
expect_not "rerun adds nothing" 'seed |added ' flow init game --stack demo
expect_out "Demo onboarding section added once" '^1$' grep -c '^## Stack: Demo' ONBOARDING.md
expect_out "generated STATUS.md is gitignored" '^shared-specs/STATUS\.md$' cat .gitignore
expect_out "generated OPEN-QUESTIONS.md is gitignored" '^shared-specs/OPEN-QUESTIONS\.md$' cat .gitignore
expect_out "flow upgrade on a fresh project: nothing to do" 'Already up to date' flow upgrade
expect_rc "init refuses unknown product types" 1 flow init spaceship
A="$WORK/app"; mkdir -p "$A" && cd "$A" && git init -q
expect_out "init app" 'seed   shared-specs/PRODUCT\.md' flow init app
expect_out "app brief asks for the problem" '^## Problem$' cat shared-specs/BRIEF.md
expect_rc "no game docs in an app" 1 test -e shared-specs/GDD.md
expect_rc "...nor concepts" 1 test -e shared-specs/CONCEPTS.md
expect_in "doctor checks the app brief" 'BRIEF.md not filled in' flow doctor --quick
cd "$P"

# --------------------------------------------------------------------------------------------------
group "SessionStart hooks"
core=$(CLAUDE_PROJECT_DIR="$P" bash "$FLOW/scripts/session-start.sh" 2>&1)
stk=$(CLAUDE_PROJECT_DIR="$P" bash "$STACK/scripts/session-start.sh" 2>&1)
if grep -q '^# Flow workflow rules' <<<"$core" && grep -q '## Setup check (core)' <<<"$core"; then ok "core hook prints rules and setup check"; else bad "core hook output" "$core"; fi
if grep -q '^# Stack rules (flow-demo)' <<<"$stk" && grep -q '## Setup check (stack)' <<<"$stk"; then ok "stack hook prints rules and setup check"; else bad "stack hook output" "$stk"; fi
if (( ${#core} < 10000 && ${#stk} < 10000 )); then ok "hook output under 10,000 chars (${#core}, ${#stk})"; else bad "hook output too long (${#core}, ${#stk})"; fi
if grep -q '\${FLOW_ROOT}' <<<"$core"; then bad "core hook left \${FLOW_ROOT} unexpanded"; else ok "core hook expands plugin paths"; fi
expect_out "core hook names the flow version (flow usage reads it back from the transcript)" "^flow plugin versions: flow $(flow version)$" printf '%s\n' "$core"
expect_out "stack hook names its own version" "^flow plugin versions: flow-demo $(flow-stack-demo version)$" printf '%s\n' "$stk"
mkdir -p "$WORK/plain"
expect_out "core hook outside a flow project" 'not set up for the flow workflow' env CLAUDE_PROJECT_DIR="$WORK/plain" bash "$FLOW/scripts/session-start.sh"
expect_rc "stack hook silent outside a flow project" 0 test -z "$(CLAUDE_PROJECT_DIR="$WORK/plain" bash "$STACK/scripts/session-start.sh")"

# --------------------------------------------------------------------------------------------------
group "Tickets (fake GitHub)"
mkdir -p .ticket-drafts
expect_out "ticket init" 'Labels and milestones ready' flow ticket init
expect_out "new ticket" '^#1 ' flow ticket new "Place building" --feature F01
expect_out "new ticket with dependency" '^#2 ' flow ticket new "Upgrade timer" --feature F01 1
expect_out "list shows both" '#2 +todo +F01 +M1' flow ticket list
expect_out "show includes the body" 'Depends on: #1' flow ticket show 2
expect_rc "set spec" 0 flow ticket set 1 spec
printf 'Spec.\n\n### Open questions\n1. Max slots?\n' >.ticket-drafts/1-spec.md
expect_rc "section Spec" 0 flow ticket section 1 Spec --file .ticket-drafts/1-spec.md
expect_out "section --out: the spec back in a draft to edit (architect apply mode)" "^#1: '## Spec' written to \.ticket-drafts/1-spec\.md$" \
  flow ticket section 1 Spec --out .ticket-drafts/1-spec.md
expect_rc "...the section's text without its heading or blank lines around it" 0 \
  bash -c 'printf "Spec.\n\n### Open questions\n1. Max slots?\n" | cmp -s - .ticket-drafts/1-spec.md'
expect_out "a saved spec carries the time it was saved (hidden on GitHub)" '^<!-- flow: spec saved [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z -->$' gh issue view 1 --json body --jq .body
expect_out "...once" '^1$' bash -c 'gh issue view 1 --json body --jq .body | grep -c "^<!-- flow: spec saved"'
gh issue view 1 --json body --jq .body | grep -v '^<!-- flow: spec saved' >"$WORK/body1.md"
expect_rc "...refused when the draft exists: a draft not saved yet is newer than the issue" 1 \
  flow ticket section 1 Spec --out .ticket-drafts/1-spec.md
expect_rc "...which stays as it was" 0 bash -c 'printf "Spec.\n\n### Open questions\n1. Max slots?\n" | cmp -s - .ticket-drafts/1-spec.md'
flow ticket section 1 Spec --file .ticket-drafts/1-spec.md >/dev/null
expect_rc "...and saved back unchanged: no blank lines added, the stamp replaced" 0 \
  bash -c 'gh issue view 1 --json body --jq .body | grep -v "^<!-- flow: spec saved" | cmp -s - "$1"' _ "$WORK/body1.md"
expect_out "...still once" '^1$' bash -c 'gh issue view 1 --json body --jq .body | grep -c "^<!-- flow: spec saved"'
# A spec the architect calls small stays small: at most 40 lines, without blank lines, prerequisites and questions.
gh issue view 1 --json body --jq .body >"$WORK/body1-before-small.md"
small_spec() { # small_spec <first line> <lines of rules>
  echo "$1"; echo
  for k in $(seq 1 "$2"); do echo "- rule $k"; done
  printf '\n### Prerequisites\n- env: A_KEY\n- cmd: sh\n\n### Recommended answers\n1. x is D1\n\n### Open questions\n1. Max slots?\n   It decides the cap.\n'
}
small_spec "Size: small (the shop)" 39 >.ticket-drafts/1-small.md
expect_out "a small spec of 40 lines is saved (its prerequisites and questions do not count)" "^#1: updated '## Spec'$" flow ticket section 1 Spec --file .ticket-drafts/1-small.md
small_spec "**Size:** small (the shop)" 40 >.ticket-drafts/1-small.md
expect_rc "one of 41 lines is refused" 1 flow ticket section 1 Spec --file .ticket-drafts/1-small.md
expect_in "...saying how long it is" '^#1: the spec says "Size: small" but has 41 lines \(at most 40' flow ticket section 1 Spec --file .ticket-drafts/1-small.md
expect_in "...and the two ways out" 'take the Size line out and write the full spec\. Nothing changed\. The draft is still in \.ticket-drafts/1-small\.md\.' \
  flow ticket section 1 Spec --file .ticket-drafts/1-small.md
expect_out "...the issue keeps the spec it had" '^Size: small \(the shop\)$' gh issue view 1 --json body --jq .body
sed 1d .ticket-drafts/1-small.md >.ticket-drafts/1-full.md
expect_out "...without the Size line it is saved" "^#1: updated '## Spec'$" flow ticket section 1 Spec --file .ticket-drafts/1-full.md
expect_rc "another section may start with it and be long" 0 bash -c 'flow ticket section 1 "Notes" --file "$1"' _ .ticket-drafts/1-small.md
rm -f .ticket-drafts/1-small.md .ticket-drafts/1-full.md
gh issue edit 1 --body-file "$WORK/body1-before-small.md" >/dev/null
expect_rc "...refused for a section the issue does not have" 1 flow ticket section 1 Nothing --out .ticket-drafts/1-none.md
expect_rc "...writing nothing" 1 test -e .ticket-drafts/1-none.md
out=$(flow ticket context 1 2>&1)
expect_out "context of a spec written, not approved: what changed since it was written" \
  "^## Since the spec was written \($(date -u +%Y-%m-%d)\)$" printf '%s\n' "$out"
expect_out "...for a rerun of the architect to check" '^Nothing changed that the spec could not know\.$' printf '%s\n' "$out"
gh issue view 1 --json body --jq .body >"$WORK/body1-stamped.md"
grep -v '^<!-- flow: spec saved' "$WORK/body1-stamped.md" >"$WORK/body1-old.md"
gh issue edit 1 --body-file "$WORK/body1-old.md" >/dev/null
expect_out "a spec saved before the stamp existed: since the ticket went to spec (more changes, never fewer)" \
  "^## Since the spec was written \($(date -u +%Y-%m-%d) - no saved time: since it went to spec\)$" flow ticket context 1
gh issue edit 1 --body-file "$WORK/body1-stamped.md" >/dev/null
expect_rc "approve refuses with open questions" 1 flow ticket approve 1
expect_out "spec-done: a spec with open questions waits for the lead's answers" \
  '#1: the spec has 1 open question\(s\) for the lead: /flow:answer 1 spec' flow ticket spec-done 1
expect_out "questions lists the spec question" '^1 open' flow ticket questions
expect_out "OPEN-QUESTIONS.md names it" 'Max slots' cat shared-specs/OPEN-QUESTIONS.md
expect_out "...and says where the shared list is" 'pinned GitHub issue "Open questions"' cat shared-specs/OPEN-QUESTIONS.md
FLOW_QUESTIONS_ISSUE= flow ticket questions >/dev/null
FLOW_QUESTIONS_ISSUE= flow ticket questions >/dev/null
expect_rc "the shared list is one issue labelled open-questions" 0 python3 -c '
import json, os; s = json.load(open(os.environ["FAKE_GH_STATE"]))
q = [i for i in s["issues"] if i["title"] == "Open questions"]
assert len(q) == 1, [i["title"] for i in s["issues"]]
labels = {l["name"] for l in q[0]["labels"]}
assert {"process", "open-questions"} <= labels, labels
assert "Max slots" in q[0]["body"] and "<!-- flow:open-questions -->" in q[0]["body"], q[0]["body"]'
expect_not "it is not a ticket" 'Open questions' flow ticket list
expect_out "process feedback still gets its own issue" 'retro note added' env FLOW_QUESTIONS_ISSUE= flow ticket retro "- general process note"
expect_rc "...not the questions issue" 0 python3 -c '
import json, os; s = json.load(open(os.environ["FAKE_GH_STATE"]))
q = [i for i in s["issues"] if i["title"] == "Open questions"][0]
assert all("general process note" not in c["body"] for c in q["comments"])
assert any(i["title"] == "Process feedback" for i in s["issues"])'
echo "questions.issue=false" >>.flow/config
expect_rc "questions.issue=false keeps it local" 0 env FLOW_QUESTIONS_ISSUE= flow ticket questions
sedi '/^questions\.issue=/d' .flow/config
printf 'Spec.\n\n### Open questions\nnone\n' >.ticket-drafts/1-spec.md
flow ticket section 1 Spec --file .ticket-drafts/1-spec.md >/dev/null
expect_out "spec-done without spec.approval=auto: the lead reviews it" 'The lead reviews it on the issue and runs /flow:approve 1' \
  flow ticket spec-done 1
expect_out "...and the ticket stays in spec" '^#1 +spec ' flow ticket list
expect_rc "approve refuses for a WRITE dev" 1 env FAKE_GH_PERMISSION=WRITE flow ticket approve 1
expect_out "approve works for the lead" 'spec -> ready' flow ticket approve 1
expect_out "next to implement" 'implement: #1' flow ticket next
expect_out "claim" 'ready -> in-progress' flow ticket claim 1
expect_not "show leaves out the status-change comments" '^status: ' flow ticket show 1
expect_out "...says they are hidden and how to see them" 'not shown: flow ticket show 1 --all' flow ticket show 1
expect_out "...and keeps the other comments" 'Answers to spec questions|^Spec\.' flow ticket show 1
expect_out "show --all keeps them" '^status: ready -> in-progress' flow ticket show 1 --all
expect_not "show --all hides nothing" 'not shown' flow ticket show 1 --all
expect_not "a ticket with nothing hidden says nothing" 'not shown' flow ticket show 2
expect_out "who" '@alice' flow ticket who
expect_out "ask" 'asked Q1' flow ticket ask 1 "Stack items?"
flow ticket ask 1 "Rarity colors?" >/dev/null
expect_out "answer Q1" 'answered Q1' flow ticket answer 1 q1 "no"
expect_out "one implementation question left" '^1 open' flow ticket questions
expect_rc "answer rejects bad ids" 1 flow ticket answer 1 x "?"
expect_out "retro note" 'retro note added' flow ticket retro 1 "- spec missed a case"
expect_out "status in STATUS.md" 'F01 \|.*\| in progress' cat shared-specs/STATUS.md
sedi 's/^| F02 | .* | M1 |/| F02 | Shipped thing | M0 |/' shared-specs/BRIEF.md
flow ticket sync >/dev/null
expect_out "features in M0 show as shipped" 'F02 \| Shipped thing \| M0 \| 0 \| 0 \| shipped' cat shared-specs/STATUS.md
expect_out "ticket init creates no M0 milestone" 'Labels and milestones ready' flow ticket init
expect_not "...on GitHub" '"M0"' cat "$FAKE_GH_STATE"
expect_not "ticket changes leave BRIEF.md alone" 'STATUS:BEGIN|in progress' cat shared-specs/BRIEF.md
expect_not "no reference section without REFERENCES.md" 'Reference suggestions' cat shared-specs/OPEN-QUESTIONS.md
before=$(flow ticket questions | cut -d' ' -f1)
cat >shared-specs/REFERENCES.md <<'REFS'
# References

## Products
1. Not a suggestion (wrong section)

## Suggestions

R1. [take] Daily login chest (F02; seen in Game A)
   Why: brings players back. Evidence: [source](https://example.com)
   Decision:
R2. [avoid] Paywalled troop slots
   Why: top complaint in reviews.
   Decision: skip - we have no troops
R3. [change] Shorter first session
   **Decision:** take, 3 minutes
R4. [new] Co-op weekend event
REFS
expect_out "undecided suggestions count as open (2 more)" "^$((before + 2)) open" flow ticket questions
expect_out "OPEN-QUESTIONS.md lists R1 (empty Decision line)" '^- R1\. \[take\] Daily login chest' cat shared-specs/OPEN-QUESTIONS.md
expect_out "and R4 (no Decision line)" '^- R4\. \[new\]' cat shared-specs/OPEN-QUESTIONS.md
expect_not "decided ones are not listed" '^- R[23]\.|Not a suggestion' cat shared-specs/OPEN-QUESTIONS.md
rm shared-specs/REFERENCES.md && flow ticket questions >/dev/null

# flow ticket section replaces the section in place (#4): one heading, whatever the draft or the body look like.
ac_count() { gh issue view 2 --json body --jq .body | awk '/^```/ { f = !f } !f && tolower($0) ~ /^##[ \t]+acceptance criteria[ \t#]*$/ { n++ } END { print n + 0 }'; }
printf '## Acceptance Criteria\n\n- [x] timer shows\n' >.ticket-drafts/2-ac.md
expect_out "section: a draft that starts with the heading" "^#2: updated '## Acceptance Criteria'" flow ticket section 2 "Acceptance Criteria" --file .ticket-drafts/2-ac.md
expect_out "...leaves one heading" '^1$' ac_count
expect_out "...with the new criteria" '^- \[x\] timer shows$' flow ticket show 2
expect_not "...instead of the old ones" 'designer: testable criteria' flow ticket show 2
expect_rc "...and the Spec section after it stays" 0 bash -c 'gh issue view 2 --json body --jq .body | grep -q "^## Spec$"'
expect_rc "the draft is removed after a verified update" 1 test -e .ticket-drafts/2-ac.md
printf 'Depends on: #1\n\n## Goal\nTimer.\n\n## acceptance criteria  \n- [ ] old\n\n## Spec\n```md\n## Acceptance Criteria\n```\n\n## Acceptance Criteria\n- [ ] older copy\n' >"$WORK/body2.md"
gh issue edit 2 --body-file "$WORK/body2.md" >/dev/null
printf -- '- [x] merged\n' | flow ticket section 2 "Acceptance Criteria" >/dev/null
expect_out "a heading in another case, and a duplicate, become one section" '^1$' ac_count
expect_out "...at the first one's place" '## Goal Timer\. ## Acceptance Criteria - \[x\] merged ## Spec' bash -c 'gh issue view 2 --json body --jq .body | grep -v "^$" | tr "\n" " "'
expect_out "...and a heading inside a code block is not a section" '^```md ## Acceptance Criteria ```' bash -c 'gh issue view 2 --json body --jq .body | sed -n "/^## Spec/,\$p" | sed 1d | grep -v "^$" | tr "\n" " "'
expect_not "...the old copies are gone" 'older copy|- \[ \] old' flow ticket show 2
printf -- '- [x] a\n\n## Acceptance Criteria\n- [x] b\n' >.ticket-drafts/2-ac.md
expect_rc "a draft with a second copy of the heading is refused" 1 flow ticket section 2 "Acceptance Criteria" --file .ticket-drafts/2-ac.md
expect_in "...saying where the draft is" 'draft is still in \.ticket-drafts/2-ac\.md' flow ticket section 2 "Acceptance Criteria" --file .ticket-drafts/2-ac.md
expect_rc "...keeping it" 0 test -f .ticket-drafts/2-ac.md
expect_out "...and the issue as it was" '^- \[x\] merged$' flow ticket show 2
rm -f .ticket-drafts/2-ac.md

# --------------------------------------------------------------------------------------------------
group "--help and unknown options do nothing (#14)"
# gh here only records that it was called; every file written after the marker would show up.
mkdir -p "$WORK/ghspy" && printf '#!/bin/sh\necho "$*" >>"%s"\nexit 1\n' "$WORK/gh-calls.log" >"$WORK/ghspy/gh" && chmod +x "$WORK/ghspy/gh"
: >"$WORK/gh-calls.log"
touch "$WORK/help-marker"
while IFS= read -r line; do
  read -ra cmd <<<"$line"
  out=$(env PATH="$WORK/ghspy:$PATH" "${cmd[@]}" 2>&1); rc=$?
  if [[ $rc == 0 && -n $out ]] && grep -qiE 'usage|^ +[a-z-]+ ' <<<"$out"; then ok "$line: usage, exit 0"
  else bad "$line (exit $rc)" "$out"; fi
done <<'CMDS'
flow --help
flow help
flow ticket --help
flow ticket new --help
flow ticket new Title --help
flow ticket section 1 Spec --help
flow ticket set 1 done -h
flow ticket claim 1 --force --help
flow ticket log 1 --help
flow ticket sync --help
flow review prepare 1 --help
flow review post 1 --help
flow doctor --help
flow upgrade --help
flow init game --stack demo --help
flow adopt --help
flow model --help
flow health prepare --help
flow usage --help
flow usage --by ticket --help
flow upstream Title --help
flow verify test --help
flow stack --help
flow stack init --help
flow stack doctor --help
flow-stack-supabase start --help
flow-stack-web setup --help
flow-stack-flutter setup --help
CMDS
expect_out "no gh call was made" '^0$' bash -c 'grep -c . "$1" || true' _ "$WORK/gh-calls.log"
expect_out "no file was written" '^$' bash -c 'find . -newer "$1" -type f -not -path "./.git/*" | head -5' _ "$WORK/help-marker"
expect_not "flutter run hands --help on to Flutter" 'Usage: flow stack flutter' flow stack flutter run --help
# Mistyped options fail instead of being ignored or taken as a title, note or number.
expect_rc "ticket new --titel fails" 1 env PATH="$WORK/ghspy:$PATH" flow ticket new --titel "X"
expect_in "...naming the option" "unknown option '--titel'" env PATH="$WORK/ghspy:$PATH" flow ticket new --titel "X"
expect_rc "ticket log --flie fails" 1 env PATH="$WORK/ghspy:$PATH" flow ticket log 1 --flie x.md
expect_rc "ticket claim --frce fails" 1 env PATH="$WORK/ghspy:$PATH" flow ticket claim 1 --frce
expect_out "...without any gh call" '^0$' bash -c 'grep -c . "$1" || true' _ "$WORK/gh-calls.log"
expect_rc "ticket list --milestone still works" 0 flow ticket list --milestone M1
expect_rc "review prepare --ful fails" 1 flow review prepare 1 --ful
expect_rc "review post --full fails (prepare only)" 1 flow review post 1 --full
expect_rc "doctor --quik fails" 1 flow doctor --quik
expect_rc "upgrade with an argument fails" 1 flow upgrade --force
expect_rc "verify test --fast fails" 1 flow verify test --fast
expect_rc "model with two agents fails" 1 flow model architect reviewer
expect_rc "usage --tikcet fails" 1 flow usage --tikcet 3
expect_in "...naming the option" 'unrecognized arguments: --tikcet' flow usage --tikcet 3
expect_rc "usage takes no shortened option (--tick)" 1 flow usage --tick 3
expect_out "nothing was written by them either" '^$' bash -c 'find . -newer "$1" -type f -not -path "./.git/*" -not -path "./shared-specs/*" | head -5' _ "$WORK/help-marker"

# --------------------------------------------------------------------------------------------------
group "Review"
echo "// change" >>sim/Runtime/LocalServer.cs
mkdir -p client-demo/Assets/Scenes && echo "scene yaml" >client-demo/Assets/Scenes/Main.demo
expect_out "prepare writes the review input" 'Wrote .ticket-drafts/1-review-input.md' flow review prepare 1
expect_out "input has the stack checklist" 'Review checklist \(stack\)' cat .ticket-drafts/1-review-input.md
expect_out "input has the ticket body" 'Depends on:' cat .ticket-drafts/1-review-input.md
expect_not "generated scenes are left out" 'scene yaml' cat .ticket-drafts/1-review-input.md
expect_not "input leaves out the workflow rules (the reviewer's prompt has those for code)" 'Flow workflow rules' cat .ticket-drafts/1-review-input.md
expect_not "input leaves out status-change comments" '^status: ' cat .ticket-drafts/1-review-input.md
expect_rc "post without a review file fails" 1 flow review post 1
flow review prepare 1 >/dev/null
printf 'MAJOR: x\nVERDICT: CHANGES_REQUESTED\n' >.ticket-drafts/1-review.md
expect_rc "post CHANGES_REQUESTED exits 2" 2 flow review post 1
expect_out "after changes were requested, the next review is a recheck on Sonnet" 'Reviewer model: sonnet' flow review prepare 1
expect_out "input of round 2 has the round 1 review" 'Review \(VERDICT: CHANGES_REQUESTED\)' cat .ticket-drafts/1-review-input.md
expect_out "...says nothing changed since" 'no code changes since the previous review' cat .ticket-drafts/1-review-input.md
expect_not "...and leaves out the change reviewed before" '^\+// change' cat .ticket-drafts/1-review-input.md
printf 'LGTM\nVERDICT: PASS\n' >.ticket-drafts/1-review.md
expect_rc "post PASS exits 0" 0 flow review post 1
expect_rc "PASS clears the recheck state" 1 test -e .ticket-drafts/1-review-last
expect_out "show keeps the latest review" 'Review \(VERDICT: PASS\)' flow ticket show 1
expect_not "...but not the earlier ones" 'CHANGES_REQUESTED' flow ticket show 1
expect_out "show --all has every review" 'Review \(VERDICT: CHANGES_REQUESTED\)' flow ticket show 1 --all
expect_out "set done closes the ticket" 'in-progress -> done' flow ticket set 1 done
expect_out "metrics counts the reviews" '#1 +M1 +2 +1' flow ticket metrics
printf -- '- spec gap: none\n- Lead: disabled buttons look enabled\n- Lead: hero panel too tall\n' >.ticket-drafts/1-retro.md
flow ticket retro 1 --file .ticket-drafts/1-retro.md >/dev/null
expect_out "lead points of a closed ticket are listed (its Q2 is moot once done)" '^2 open' flow ticket questions
expect_out "OPEN-QUESTIONS.md lists L2" 'L2: hero panel too tall' cat shared-specs/OPEN-QUESTIONS.md
expect_out "answer a lead point" 'answered L1' flow ticket answer 1 l1 "make disabled buttons grey"
expect_out "answered lead point disappears" '^1 open' flow ticket questions
expect_not "L1 no longer listed" 'L1: disabled' cat shared-specs/OPEN-QUESTIONS.md
rm -rf client-demo
# Contract files: the ones the change touches go in whole, the others are only named.
R="$WORK/review-contract"; mkdir -p "$R" && cd "$R" && git init -q
flow init game --stack demo >/dev/null 2>&1
git add -A && git commit -qm init
echo "// change" >>sim/Runtime/LocalServer.cs
flow review prepare 1 >/dev/null
expect_out "unchanged contract files are only named" 'Unchanged contract files.*shared-specs/proto/game\.proto' cat .ticket-drafts/1-review-input.md
expect_not "...not included" 'message ClientEnvelope' cat .ticket-drafts/1-review-input.md
printf '\nmessage Extra {}\n' >>shared-specs/proto/game.proto
flow review prepare 1 >/dev/null
expect_out "a changed contract file is included whole" 'game\.proto \(changed in this ticket\)' cat .ticket-drafts/1-review-input.md
expect_out "...with all its messages" 'message ClientEnvelope' cat .ticket-drafts/1-review-input.md
expect_out "...and the unchanged ones are still named" 'Unchanged contract files.*balance\.proto' cat .ticket-drafts/1-review-input.md
# Rechecks: after a review that asked for changes, only the changes since (its own fake GitHub).
export FAKE_GH_STATE="$WORK/gh-recheck.json"
flow ticket init >/dev/null 2>&1
flow ticket new "Recheck" --feature F01 >/dev/null
RI=.ticket-drafts/1-review-input.md
expect_not "a first review names no model unless model.reviewer is set" 'Reviewer model' flow review prepare 1
cp .flow/config "$WORK/recheck-config"
echo "model.reviewer=sonnet" >>.flow/config
expect_out "...and names it when it is" 'Reviewer model: sonnet' flow review prepare 1
cp "$WORK/recheck-config" .flow/config
flow review prepare 1 >/dev/null
printf 'MAJOR: x\nVERDICT: CHANGES_REQUESTED\n' >.ticket-drafts/1-review.md
flow review post 1 >/dev/null 2>&1
echo "// fix" >>sim/Runtime/Clock.cs
expect_out "the next prepare is a recheck on Sonnet" 'Reviewer model: sonnet' flow review prepare 1
expect_out "...that says what to check" 'REVIEW ROUND 2: RECHECK' cat "$RI"
expect_out "...with the previous review" 'Review \(VERDICT: CHANGES_REQUESTED\)' cat "$RI"
expect_out "...the fix" '^\+// fix' cat "$RI"
expect_not "...but not the change reviewed before" '^\+// change' cat "$RI"
expect_not "...nor the contract it changed" 'game\.proto \(changed in this ticket\)|message ClientEnvelope' cat "$RI"
expect_out "...which it names as changed before the previous review, not as unchanged" \
  'changed before the previous review \(reviewed then.*game\.proto' cat "$RI"
expect_not "...nowhere as unchanged" 'Unchanged contract files.*game\.proto' cat "$RI"
expect_out "...and the ticket's files for context" 'LocalServer\.cs' cat "$RI"
echo "model.recheck=opus" >>.flow/config
expect_out "model.recheck picks the recheck's model" 'Reviewer model: opus' flow review prepare 1
expect_out "flow model lists it" '^recheck +opus$' flow model
cp "$WORK/recheck-config" .flow/config
expect_out "flow model shows its default" '^recheck +sonnet \(default\)$' flow model
expect_out "--full reviews everything again" 'Full review \(--full\)' flow review prepare 1 --full
expect_out "...with the whole diff" '^\+// change' cat "$RI"
expect_not "...and no recheck" 'REVIEW ROUND 2' cat "$RI"
git add -A && git commit -qm wip
echo "// more" >>sim/Runtime/Clock.cs
expect_out "a commit since the previous review makes it a full review" 'Full review \(HEAD moved' flow review prepare 1
expect_not "...with no recheck" 'REVIEW ROUND 2' cat "$RI"
printf 'LGTM\nVERDICT: PASS\n' >.ticket-drafts/1-review.md
flow review post 1 >/dev/null 2>&1
expect_rc "PASS clears the recheck state" 1 test -e .ticket-drafts/1-review-last
expect_not "...so the next review is a full one" 'recheck|Full review' flow review prepare 1
# On a ticket branch the review covers everything since the branch left the default branch, committed or not
# (a loop run that ended blocked committed its work as WIP), and none of the default branch's own commits.
git add -A && git commit -qm "main work"
git switch -q -c story/1-recheck
echo "// wip work" >>sim/Runtime/Clock.cs && git add -A && git commit -qm "WIP Recheck (#1)"
echo "// after wip" >>sim/Runtime/LocalServer.cs
flow review prepare 1 >/dev/null
expect_out "the review covers the ticket's committed work (it saw only uncommitted changes)" '^\+// wip work' cat "$RI"
expect_out "...and what is not committed yet" '^\+// after wip' cat "$RI"
expect_not "...not the default branch's commits" '^\+// more' cat "$RI"
git add -A && git commit -qm "Recheck (#1)"
git switch -q main && echo "// main later" >sim/Runtime/MainLater.cs && git add -A && git commit -qm "Another ticket merged"
git switch -q story/1-recheck && git merge -q --no-ff main -m "Merge main into story/1-recheck"
flow review prepare 1 >/dev/null
expect_not "commits merged in from the default branch are not reviewed again" 'main later' cat "$RI"
expect_out "...the ticket's own still are" '^\+// wip work' cat "$RI"
flow ticket new "Stacked" --feature F01 1 >/dev/null
git switch -q -c story/2-stacked
echo "// stacked work" >>sim/Runtime/Clock.cs && git add -A && git commit -qm "WIP Stacked (#2)"
flow review prepare 2 >/dev/null
expect_out "a ticket started from its unmerged dependency's branch: its own work" '^\+// stacked work' cat .ticket-drafts/2-review-input.md
expect_not "...not the dependency's" '^\+// (wip work|after wip)' cat .ticket-drafts/2-review-input.md
git switch -q main
# The reviewer's model by the change: a small one without contract or database files goes to Sonnet.
R="$WORK/review-size"; mkdir -p "$R" && cd "$R" && git init -q
flow init game --stack demo >/dev/null 2>&1
git add -A && git commit -qm init
cp .flow/config "$WORK/size-config"
echo "// small" >>sim/Runtime/LocalServer.cs
expect_out "a small change is reviewed on Sonnet" '^Reviewer model: sonnet$' flow review prepare 1
expect_out "...saying why" '^A small change \(1 of at most 150 changed lines' flow review prepare 1
awk 'BEGIN { for (i = 1; i <= 149; i++) print "// line " i }' >>sim/Runtime/LocalServer.cs
expect_out "150 changed lines are still small" '^Reviewer model: sonnet$' flow review prepare 1
echo "// one more" >>sim/Runtime/LocalServer.cs
expect_not "151 are not: the reviewer's own model (Opus)" 'Reviewer model|small change' flow review prepare 1
echo "review.small_lines=0500" >>.flow/config
expect_out "review.small_lines= sets the limit (leading zero: decimal)" '^A small change \(151 of at most 500' flow review prepare 1
echo "model.small_review=haiku" >>.flow/config
expect_out "model.small_review= picks the model" '^Reviewer model: haiku$' flow review prepare 1
expect_out "flow model lists it" '^small_review +haiku$' flow model
echo "review.small_lines=0" >>.flow/config
expect_not "review.small_lines=0 turns it off" 'Reviewer model|small change' flow review prepare 1
cp "$WORK/size-config" .flow/config
expect_out "flow model shows its default" '^small_review +sonnet \(default\)$' flow model
git checkout -q -- sim/Runtime/LocalServer.cs
echo "// small" >>sim/Runtime/LocalServer.cs
echo "model.reviewer=opus" >>.flow/config
expect_out "a project's model.reviewer= is kept for small changes too" '^Reviewer model: opus$' flow review prepare 1
echo "model.small_review=sonnet" >>.flow/config
expect_out "...unless it sets model.small_review= as well" '^Reviewer model: sonnet$' flow review prepare 1
cp "$WORK/size-config" .flow/config
printf '\nmessage Extra {}\n' >>shared-specs/proto/game.proto
expect_not "a contract change keeps the reviewer's model, however small" 'Reviewer model|small change' flow review prepare 1
git checkout -q -- shared-specs/proto/game.proto
mkdir -p server-go/migrations && echo "alter table saves enable row level security;" >server-go/migrations/002_rls.sql
expect_not "...and so does a database change (.sql)" 'Reviewer model|small change' flow review prepare 1
rm -rf server-go/migrations
expect_out "a small change again once they are gone" '^Reviewer model: sonnet$' flow review prepare 1
export FAKE_GH_STATE="$WORK/gh.json"
cd "$P"

# --------------------------------------------------------------------------------------------------
group "Doctor"
# CI machines have no Claude Code; doctor rightly reports it, so give these checks a stand-in.
if ! have claude; then printf '#!/bin/sh\necho "2.1.0 (Claude Code)"\n' >"$WORK/bin/claude"; chmod +x "$WORK/bin/claude"; fi
expect_in "doctor names the project" 'flow project: type game, stacks demo' flow doctor --quick
expect_in "doctor flags the empty brief" 'BRIEF.md not filled in' flow doctor --quick
expect_in "doctor includes the stack checks" 'Stack: Demo' flow doctor --quick
expect_not "hook mode skips the stack checks" 'Stack: Demo|no Demo project' env FLOW_SKIP_STACK=1 flow doctor --quick
printf 'type=app\nstack=demo\n' >.flow/config
expect_not "no brief check for other product types" 'BRIEF.md not filled' flow doctor --quick
printf 'type=game\nstack=demo\nmin.flow=99.0.0\n' >.flow/config
expect_in "doctor fails when flow is older than min.flow" 'FAIL  flow plugin [0-9.]+ is older than this project needs \(99\.0\.0\)' flow doctor --quick
expect_in "the session-start check shows it too" 'older than this project needs' env FLOW_SKIP_STACK=1 flow doctor --quick --brief
printf 'type=game\nstack=demo\nmin.flow=0.9.0\n' >.flow/config
expect_not "versions compare by number (0.10.0 is newer than 0.9.0)" 'flow plugin .* is older' flow doctor --quick
printf 'type=game\nstack=demo\nmin.flow=0.1.0\nmin.flow-demo=99.0.0\n' >.flow/config
expect_not "an older min.flow is fine" 'flow plugin .* is older' flow doctor --quick
expect_in "doctor fails when flow-demo is older than min.flow-demo" 'FAIL  flow-demo plugin [0-9.]+ is older than this project needs' flow doctor --quick
printf 'type=game\nstack=demo\n' >.flow/config

# --------------------------------------------------------------------------------------------------
group "Ticket branches"
git add -A >/dev/null && git commit -qm "test state"
expect_out "branch creates story/N-<slug>" 'created story/2-upgrade-timer' flow ticket branch 2
expect_out "on the new branch" '^story/2-upgrade-timer$' git branch --show-current
expect_out "branch again: already there" 'already on story/2-upgrade-timer' flow ticket branch 2
git switch -q main
expect_out "branch from main reuses the existing branch" 'switched to story/2-upgrade-timer' flow ticket branch 2
git switch -q main && git branch -q story/3-old-name && flow ticket new "Renamed later" >/dev/null 2>&1
expect_out "a branch with an older slug is reused" 'switched to story/3-old-name' flow ticket branch 3
git switch -q main
git checkout -q -- . && git add -A >/dev/null && git commit -qm "regenerated files" >/dev/null
echo wip >notes.txt
expect_rc "branch refuses with unrelated uncommitted changes" 1 flow ticket branch 2
expect_in "it names them" '^  notes\.txt$' flow ticket branch 2
expect_out "and stays on main" '^main$' git branch --show-current
expect_out "--carry takes them along" 'switched to story/2-upgrade-timer' flow ticket branch 2 --carry
expect_rc "the file came along" 0 test -f notes.txt
rm notes.txt && git switch -q main
echo "- regenerated" >>shared-specs/OPEN-QUESTIONS.md
echo "- regenerated" >>shared-specs/STATUS.md
expect_out "regenerated files alone do not block the switch" 'switched to story/2-upgrade-timer' flow ticket branch 2
expect_rc "and are not carried along" 0 test -z "$(git status --porcelain)"
git switch -q main
echo "A new pitch line." >>shared-specs/BRIEF.md
expect_rc "a real BRIEF.md edit blocks the switch" 1 flow ticket branch 2
git checkout -q -- shared-specs/BRIEF.md
git init -q --bare "$WORK/origin.git" && git remote add origin "$WORK/origin.git"
git switch -q story/2-upgrade-timer
expect_out "push pushes the ticket branch" 'Pushed story/2-upgrade-timer\.' flow ticket push
expect_rc "it is on origin" 0 git ls-remote --exit-code --heads origin story/2-upgrade-timer
python3 -c '
import json, os; p = os.environ["FAKE_GH_STATE"]; s = json.load(open(p))
s.setdefault("prs", []).append({"number": 7, "headRefName": "story/2-upgrade-timer", "state": "MERGED"})
json.dump(s, open(p, "w"))'
git commit -q --allow-empty -m "late fix"
expect_out "after its PR merged, push moves to a fresh branch" 'PR #7 .* already merged.* story/2-upgrade-timer-2' flow ticket push
expect_rc "the fresh branch is on origin" 0 git ls-remote --exit-code --heads origin story/2-upgrade-timer-2
git switch -q main
expect_rc "push refuses on main" 1 flow ticket push
git init -q --bare "$WORK/develop.git" && git remote set-url origin "$WORK/develop.git" && git switch -q -c develop
git push -q origin develop && git -C "$WORK/develop.git" symbolic-ref HEAD refs/heads/develop
expect_in "...and on a default branch with another name" 'Not on a ticket branch \(current: develop\)' flow ticket push
git remote set-url origin "$WORK/origin.git" && git switch -q main && git branch -q -D develop
git push -q origin main
git switch -q story/2-upgrade-timer
echo "9. Only on this branch?" >>shared-specs/BRIEF.md
FLOW_QUESTIONS_ISSUE= flow ticket questions >/dev/null
expect_out "local list: the working copy's brief" 'Only on this branch' cat shared-specs/OPEN-QUESTIONS.md
expect_rc "shared list: the brief on the default branch, not a teammate's branch" 0 python3 -c '
import json, os; s = json.load(open(os.environ["FAKE_GH_STATE"]))
q = [i for i in s["issues"] if i["title"] == "Open questions"][0]
assert "Only on this branch" not in q["body"], q["body"]'
git checkout -q -- shared-specs/BRIEF.md && git switch -q main
# Where a new ticket branch starts. These tickets are throwaway: the issue state is restored afterwards.
cp "$FAKE_GH_STATE" "$WORK/gh-before-base.json"
newnum() { flow ticket new "$@" 2>/dev/null | grep -oE '^#[0-9]+' | tr -d '#'; }
s2=$(git rev-parse story/2-upgrade-timer)
git switch -q story/2-upgrade-timer && git commit -q --allow-empty -m "only on #2"
ind=$(newnum "Independent work")
expect_out "a new branch starts from the default branch, not the checked-out one" \
  "created story/$ind-independent-work from main$" flow ticket branch "$ind"
expect_rc "...so it has none of the other ticket's commits" 1 git merge-base --is-ancestor story/2-upgrade-timer HEAD
git switch -q main && git commit -q --allow-empty -m "Another ticket merged meanwhile"
dep=$(newnum "Builds on the timer" 2)
out=$(flow ticket branch "$dep" 2>&1)
expect_out "one unmerged dependency with a branch: it starts there" \
  "created story/$dep-builds-on-the-timer from story/2-upgrade-timer: it depends on #2, which is not merged yet" printf '%s\n' "$out"
expect_rc "...with that branch's commits" 0 git merge-base --is-ancestor story/2-upgrade-timer HEAD
expect_out "...and the default branch's newer commits are merged in" \
  "^#$dep: merged main into story/$dep-builds-on-the-timer \([0-9]+ commit\(s\) merged since the branch was made\)$" printf '%s\n' "$out"
expect_rc "...so it has them" 0 git merge-base --is-ancestor main HEAD
git switch -q main
gh issue close 2 >/dev/null
done_dep=$(newnum "After the timer" 2)
expect_out "a merged (closed) dependency: from the default branch" \
  "created story/$done_dep-after-the-timer from main$" flow ticket branch "$done_dep"
git switch -q main
gh issue reopen 2 >/dev/null
both=$(newnum "Needs both" 2 "$ind")
expect_out "two unmerged dependencies with branches: from the default branch, naming them" \
  "dependencies #2, #$ind are not merged yet" flow ticket branch "$both"
git switch -q main
git clone -q "$WORK/origin.git" "$WORK/teammate"
(cd "$WORK/teammate" && echo shared >teammate.txt && git add teammate.txt &&
  git commit -qm "A teammate's merged ticket" && git push -q origin main)
fresh=$(newnum "After a teammate merged")
expect_out "it fetches first and starts from origin's newer default branch" \
  "created story/$fresh-after-a-teammate-merged from origin/main$" flow ticket branch "$fresh"
expect_rc "...with the teammate's commit" 0 test -f teammate.txt
spec=$(newnum "Specced elsewhere")
(cd "$WORK/teammate" && git switch -q -c "story/$spec-specced-elsewhere" &&
  git commit -q --allow-empty -m "Spec for Specced elsewhere" && git push -q origin "story/$spec-specced-elsewhere")
git switch -q main
expect_out "a ticket branch a teammate just pushed is found (fetched first)" \
  "switched to story/$spec-specced-elsewhere \(from origin\)" flow ticket branch "$spec"
git switch -q main
expect_out "switching to an older ticket branch merges what it misses" \
  "^#2: merged origin/main into story/2-upgrade-timer \([0-9]+ commit\(s\) merged since the branch was made\)$" flow ticket branch 2
expect_rc "...the teammate's commit too" 0 test -f teammate.txt
expect_not "...and a rerun on that branch (spec, then implement later) has nothing left to merge" 'merg|commit\(s\)' flow ticket branch 2
git switch -q main
for n in "$ind" "$dep" "$done_dep" "$both" "$fresh" "$spec"; do
  git branch --list "story/$n-*" --format='%(refname:short)' | while read -r b; do git branch -q -D "$b"; done
done
git branch -q -f story/2-upgrade-timer "$s2"  # drop the "only on #2" commit and the merges
cp "$WORK/gh-before-base.json" "$FAKE_GH_STATE"

# --------------------------------------------------------------------------------------------------
group "Loop (flow loop)"
# A fake `claude -p "/flow:implement N"` that acts the ticket out as FAKE_CLAUDE_PLAN says ("7=blocked 9=dirty";
# default done) and records its arguments. A file $WORK/limit-N makes the next run of N stop at the usage limit
# (with "json" in it, as Claude Code 2 says it: a JSON result with the API's error and the reset time).
# blocked-once: blocked on the first run, done on the next; unblock-M: done, and sets M ready (the lead answered);
# researched: done, with a [researched] decision. strayfail: no result, an untracked file left, and the rescue fails. status-stop: runs flow loop status, flow loop stop and status again
# (into $WORK/status-during, stop-out, status-stop), then done. hangclean: hangs like hang, with nothing uncommitted. A $WORK/limit-N with "notime": a limit message
# without its reset time.
# `claude -p "/flow:spec N"` writes a spec as FAKE_CLAUDE_SPEC says ("7=questions 8=blocked 9=self"; default: no
# open questions, committed and pushed, approved by flow loop; self: the session runs spec-done itself;
# background: ends its turn while the architect still runs; nosave: ends with the spec's questions left, having
# saved nothing; dirty: the same, leaving a file uncommitted; stop: runs flow loop stop, then as the default;
# depends-M: as the default, and the spec found the ticket builds on #M: flow ticket depends N M;
# needs: as the default, with a prerequisite this machine lacks; recommended: one question that no rule or number
# depends on, with a recommendation, and the session runs spec-done itself).
# FAKE_SUBAGENTS: the result's subagent_stats.
mkdir -p "$WORK/fakeclaude"
cat >"$WORK/fakeclaude/claude" <<'FAKE'
#!/usr/bin/env bash
set -eu
{ printf '%s\n' "$@"; echo "CLAUDECODE=${CLAUDECODE:-unset}"; echo "FLOW_SPEC_APPROVAL=${FLOW_SPEC_APPROVAL:-unset}"
  echo "LOOP_TEST_DB=${LOOP_TEST_DB:-unset} LOOP_TEST_OWN=${LOOP_TEST_OWN:-unset} ANTHROPIC_API_KEY=${ANTHROPIC_API_KEY:-unset}"
  echo "CLAUDE_CODE_DISABLE_BACKGROUND_TASKS=${CLAUDE_CODE_DISABLE_BACKGROUND_TASKS:-unset}"
  echo "BASH_DEFAULT_TIMEOUT_MS=${BASH_DEFAULT_TIMEOUT_MS:-unset} BASH_MAX_TIMEOUT_MS=${BASH_MAX_TIMEOUT_MS:-unset}"; echo ---; } >>"$WORK/claude-args"
step=$(printf '%s' "$2" | sed -n 's|^/flow:\([a-z]*\) [0-9]*$|\1|p')
n=$(printf '%s' "$2" | sed -n 's|^/flow:[a-z]* \([0-9]*\)$|\1|p')
sid="" prev="" resume=""
for a in "$@"; do
  if [[ $prev == --session-id ]]; then sid=$a; fi
  if [[ $prev == --resume ]]; then resume=$a; sid=$a; fi
  prev=$a
done
if [[ -n $resume ]]; then n=$(printf '%s\n' "$2" | sed -n '1s/^Ticket #\([0-9]*\):.*/\1/p'); step=implement; fi
limit_say() { # limit_say <content of $WORK/limit-N>: the usage limit's message, and exit 1
  if [[ $1 == json ]]; then
    python3 -c 'import json; print(json.dumps({"type": "result", "subtype": "success", "is_error": True,
      "terminal_reason": "api_error", "api_error_status": 429, "api_error_type": "rate_limit_error",
      "api_error": "usage_limit_reached", "total_cost_usd": 0, "num_turns": 1,
      "result": "You\x27ve hit your 5-hour limit \u00b7 resets 4:40pm (Europe/Istanbul)"}))'
  elif [[ $1 == notime ]]; then
    echo "Claude usage limit reached."
  else
    echo "Claude usage limit reached. Your limit will reset at 5pm."
  fi
  exit 1
}
say() { # the last reply: plain text, or with FAKE_CLAUDE_JSON the JSON result of --output-format json
  if [[ -z ${FAKE_CLAUDE_JSON:-} ]]; then echo "$1"; return; fi
  echo "a warning on stderr" >&2
  python3 -c 'import json, os, sys; r = {"type": "result", "subtype": "success", "is_error": False,
    "result": "Done.\n" + sys.argv[1], "session_id": sys.argv[2], "total_cost_usd": 1.25, "num_turns": 12,
    "permission_denials": json.loads(os.environ.get("FAKE_DENIALS") or "[]")}
if os.environ.get("FAKE_SUBAGENTS"): r["subagent_stats"] = json.loads(os.environ["FAKE_SUBAGENTS"])
print(json.dumps(r))' "$1" "$sid"
}
if [[ $step == spec ]]; then
  splan=$(printf ' %s ' "${FAKE_CLAUDE_SPEC:-}" | sed -n "s/.* $n=\([a-z0-9-]*\) .*/\1/p")
  if [[ ${splan:-} == fail ]]; then say "Error: not logged in"; exit 1; fi
  flow ticket set "$n" spec >/dev/null
  flow ticket branch "$n" >/dev/null
  if [[ -f $WORK/limit-$n ]]; then
    how=$(cat "$WORK/limit-$n"); rm "$WORK/limit-$n"; echo wip >"wip-spec-$n.txt"
    limit_say "$how"
  fi
  if [[ ${splan:-} == stop ]]; then flow loop stop >/dev/null 2>&1 || true; fi  # then as the default
  case "${splan:-}" in
    blocked)
      flow ticket log "$n" "Loop: the push failed" >/dev/null
      flow ticket set "$n" blocked >/dev/null
      say "LOOP RESULT: blocked - the push failed" ;;
    background)
      say "The architect is still working and hasn't changed any files yet. I'll wait for its completion notification." ;;
    nosave)
      say "LOOP RESULT: questions - 1 open question(s)" ;;
    dirty)
      echo draft >"spec-dirty-$n.txt"
      say "LOOP RESULT: questions - 1 open question(s)" ;;
    questions)
      printf "Spec.\n\n### Open questions\n1. How many coins?\n   Recommended: 50, as ECONOMY.md's chests.\n" >".ticket-drafts/$n-spec.md"
      flow ticket section "$n" Spec --file ".ticket-drafts/$n-spec.md" >/dev/null
      say "LOOP RESULT: questions - 1 open question(s)" ;;
    recommended)
      printf 'Ports one intent (recommended, question 1).\n\n### Open questions\n1. [no rule or number] Which later ticket ports\n   the other intent? Recommended: #98 (it owns the envelope).\n' >".ticket-drafts/$n-spec.md"
      flow ticket section "$n" Spec --file ".ticket-drafts/$n-spec.md" >/dev/null
      flow ticket spec-done "$n" >"$WORK/spec-done-$n"
      say "LOOP RESULT: done" ;;
    *)
      needs=""
      if [[ ${splan:-} == needs ]]; then needs=$'### Prerequisites\n- env: LOOP_TEST_MISSING (a key)\n\n'; fi
      printf 'Spec.\n\n%s### Open questions\nnone\n' "$needs" >".ticket-drafts/$n-spec.md"
      flow ticket section "$n" Spec --file ".ticket-drafts/$n-spec.md" >/dev/null
      echo "contract $n" >"spec-$n.txt"
      git add "spec-$n.txt" && if [[ -f wip-spec-$n.txt ]]; then git add "wip-spec-$n.txt"; fi
      git commit -qm "Spec for ticket $n (#$n)"
      flow ticket push >/dev/null
      if [[ ${splan:-} == self ]]; then flow ticket spec-done "$n" >/dev/null; fi
      case "${splan:-}" in depends-*) flow ticket depends "$n" "${splan#depends-}" >/dev/null ;; esac
      say "LOOP RESULT: done" ;;
  esac
  exit 0
fi
plan=$(printf ' %s ' "${FAKE_CLAUDE_PLAN:-}" | sed -n "s/.* $n=\([a-z0-9-]*\) .*/\1/p")
done_path() {
  if [[ ${plan:-} == decided ]]; then
    flow ticket decide "$n" "Panels slide in from the right (same as the shop)" >/dev/null
    flow ticket retro "$n" "- Lead: Is the shop button big enough?" >/dev/null
  fi
  if [[ ${plan:-} == researched ]]; then
    flow ticket decide "$n" --researched "How many coins does a chest cost? -> 50 (rivals charge 40-60; confidence high)" >/dev/null
    flow ticket decide "$n" --researched "How long does a chest take to open? -> 4 hours (genre norm 3-8 h; confidence low)" >/dev/null
  fi
  if [[ ${plan:-} == unblock-* ]]; then flow ticket set "${plan#unblock-}" ready >/dev/null; fi
  if [[ ${plan:-} == answer-* ]]; then sleep 1; flow ticket answer "${plan#answer-}" Q1 "blue" >/dev/null; fi
  echo "work $n" >"loop-$n.txt"
  git add "loop-$n.txt" && if [[ -f wip-$n.txt ]]; then git add "wip-$n.txt"; fi
  git commit -qm "Ticket $n (#$n)"
  if [[ ${plan:-} != unticked ]]; then printf -- '- [x] works\n' | flow ticket section "$n" "Acceptance Criteria" >/dev/null; fi
  flow ticket set "$n" review >/dev/null
  printf '### Review (VERDICT: PASS)\n\nNo findings.\n' | flow ticket log "$n" >/dev/null
  flow ticket push >/dev/null
  if [[ ${plan:-} == dirty ]]; then echo stray >"stray-$n.txt"; fi
  if [[ ${plan:-} == failverify ]]; then touch .ticket-drafts/fail-verify; fi
  if [[ ${plan:-} == flakyverify ]]; then touch .ticket-drafts/flaky-verify; fi
  say "**LOOP RESULT: done**"
}
# The loop's retry after an API error, or its rescue of an unfinished run, in the same session.
if [[ -n $resume ]]; then
  case "$2" in
    *"previous turn stopped on an API"*) done_path; exit 0 ;;
    *"ended without finishing"*)
      case "${plan:-}" in
        crash) echo "No conversation found with session ID: $resume"; exit 1 ;;
        dirty) say "LOOP RESULT: done"; exit 0 ;;
        noresult|econn|ratetext|asknoresult|strayfail) echo "The rescue failed too"; exit 1 ;;
        hang-limit) echo "Claude usage limit reached. Your limit will reset at 5pm."; exit 1 ;;
      esac
      git add -A . && git commit -qm "WIP Loop (#$n)" && flow ticket push >/dev/null
      flow ticket set "$n" blocked >/dev/null
      say "LOOP RESULT: blocked - stopped before the tests were green"; exit 0 ;;
  esac
fi
if [[ ${plan:-} == crash ]]; then echo "Error: something broke before the session started"; exit 1; fi
if [[ -f $WORK/limit-$n ]]; then
  how=$(cat "$WORK/limit-$n"); rm "$WORK/limit-$n"
  if [[ ${plan:-} == limit-wip ]]; then flow ticket claim "$n" >/dev/null; flow ticket branch "$n" >/dev/null; echo wip >"wip-$n.txt"; fi
  limit_say "$how"
fi
flow ticket claim "$n" >/dev/null
flow ticket branch "$n" >/dev/null
if [[ ${plan:-} == blocked-once ]]; then
  if [[ -f $WORK/blocked-once-$n ]]; then plan=done; else touch "$WORK/blocked-once-$n"; plan=blocked; fi
fi
case "${plan:-done}" in
  blocked)
    flow ticket ask "$n" "How many coins does it cost?
Recommended: 40, as the other chests." >/dev/null
    flow ticket set "$n" blocked >/dev/null
    say "LOOP RESULT: blocked - asked Q1 about the coin cost" ;;
  setup|denied)
    flow ticket log "$n" "Loop: a check could not run" >/dev/null
    flow ticket set "$n" blocked >/dev/null
    say "LOOP RESULT: blocked - setup: flow verify could not run (Demo is open)" ;;
  hang|hang-limit) echo "half done $n" >"wip-$n.txt"; ( trap '' TERM; exec sleep "38.$SLEEP_TAG" ) & sleep "37.$SLEEP_TAG" ;;
  hangclean) ( trap '' TERM; exec sleep "38.$SLEEP_TAG" ) & sleep "37.$SLEEP_TAG" ;;
  status-stop)
    flow loop status >"$WORK/status-during" 2>&1 || true
    flow loop stop >"$WORK/stop-out" 2>&1 || true
    flow loop status >"$WORK/status-stop" 2>&1 || true
    done_path ;;
  noresult) say "I stopped before the end." ;;
  strayfail) echo "half done $n" >"stray-$n.txt"; say "I stopped before the end." ;;
  ratetext) say "I added the rate limit to the shop API and stopped before the tests." ;;
  asknoresult) flow ticket ask "$n" "Which color?" >/dev/null; say "I stopped before the end." ;;
  econn) say "The tests hit ECONNREFUSED on localhost: the local server is down." ;;
  overloaded) echo 'API Error: 529 {"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}'; exit 1 ;;
  *) done_path ;;
esac
FAKE
chmod +x "$WORK/fakeclaude/claude"
export WORK  # the fake records its arguments there
unset CLAUDE_CODE_DISABLE_BACKGROUND_TASKS BASH_DEFAULT_TIMEOUT_MS BASH_MAX_TIMEOUT_MS  # the loop's defaults
export FLOW_LOOP_VERIFY=off  # the loop's own flow verify: on only in the tests that check it
# drop_branches <N>: ticket N's branches, here and on origin (the gh state is restored after a group, so its
# ticket numbers come again and must not find these).
drop_branches() {
  git branch --list "story/$1-*" --format='%(refname:short)' | while read -r b; do git branch -q -D "$b"; done
  git branch -r --list "origin/story/$1-*" --format='%(refname:short)' | while read -r b; do
    git push -q origin --delete "${b#origin/}" 2>/dev/null || git branch -q -r -D "$b"; done
}
FC="$WORK/fakeclaude:$PATH"
cp "$FAKE_GH_STATE" "$WORK/gh-before-loop.json"
git switch -q main
first=$(newnum "Loop first") && blocked=$(newnum "Loop blocked") && after=$(newnum "Loop after first" "$first")
later=$(newnum "Loop later") && limited=$(newnum "Loop limited") && dirty=$(newnum "Loop dirty")
NUMS="$first $blocked $after $later $limited $dirty" python3 -c '
import json, os; p = os.environ["FAKE_GH_STATE"]; s = json.load(open(p)); ns = set(map(int, os.environ["NUMS"].split()))
for i in s["issues"]:
    if i["number"] in ns: i["milestone"] = {"title": "M9"}
json.dump(s, open(p, "w"))'
for n in "$first" "$blocked" "$after" "$later" "$limited" "$dirty"; do flow ticket set "$n" ready >/dev/null; done
expect_out "loop-next: the first ready ticket with merged dependencies, to implement" "^next	$first	Loop first	implement$" flow ticket loop-next M9
expect_out "...then the others" "^then	$blocked	Loop blocked	implement$" flow ticket loop-next M9
expect_out "...and the ready ones waiting for merges" "^waits	$after	Loop after first	#$first \(ready\)$" flow ticket loop-next M9
expect_out "dry run names the first ticket" "First: #$first Loop first" env PATH="$FC" flow loop M9 --dry-run
expect_out "...the alternatives" "Then, as things stand: #$blocked Loop blocked" env PATH="$FC" flow loop M9 --dry-run
expect_out "...and what waits for a merge" "#$after Loop after first: needs #$first \(ready\) merged" env PATH="$FC" flow loop M9 --dry-run
expect_out "...and that only the lead's approved specs run" 'specs: only the ones the lead approved \(ready\)' env PATH="$FC" flow loop M9 --dry-run
# flow init seeds server-go/go.mod where go is installed: flow-demo then allows go too (#45).
gorules=""; if [[ -f server-go/go.mod ]]; then gorules=' Bash\(go:\*\) Bash\(gofmt:\*\)'; fi
expect_out "...what its sessions may run besides flow and git: the stacks' commands" "also allowed: Bash\\(dotnet build:\\*\\) Bash\\(dotnet test:\\*\\)$gorules;\$" env PATH="$FC" flow loop M9 --dry-run
echo "loop.allow=Bash(make lint:*)" >>.flow/config && git commit -qm "Loop allow" .flow/config
expect_out "...then the project's" "also allowed: Bash\\(dotnet build:\\*\\) Bash\\(dotnet test:\\*\\)$gorules Bash\\(make lint:\\*\\);\$" \
  env PATH="$FC" flow loop M9 --dry-run
git reset -q --hard HEAD~1
expect_out "...and at the usage limit it stops unless --wait" 'at the usage limit: stop \(rerun to resume\)' env PATH="$FC" flow loop M9 --dry-run
expect_out "...with --wait it waits for the reset" 'at the usage limit: wait for its reset and resume' env PATH="$FC" flow loop M9 --dry-run --wait
expect_rc "...and runs no session" 1 test -e "$WORK/claude-args"
echo stray >stray.txt
expect_rc "uncommitted changes stop it before anything runs" 1 env PATH="$FC" flow loop M9
expect_in "...naming them" '^  stray\.txt$' env PATH="$FC" flow loop M9
rm stray.txt
echo "loop.permission_mode=bypassPermissions" >>.flow/config
expect_in "it never bypasses permissions" 'never bypasses permissions' env PATH="$FC" flow loop M9 --dry-run
grep -v '^loop\.' .flow/config >.flow/config.tmp && mv .flow/config.tmp .flow/config
expect_rc "--max must be a number" 1 env PATH="$FC" flow loop M9 --max lots
expect_in "report: nothing before the first run" 'no run to report yet' flow loop report
out=$(env PATH="$FC" CLAUDECODE=1 FAKE_CLAUDE_JSON=1 FAKE_CLAUDE_PLAN="$blocked=blocked" flow loop M9 --max 2 2>&1)
expect_out "a finished ticket: done and pushed" "#$first Loop first: done, story/$first-loop-first pushed \(open the PR: gh pr create" printf '%s\n' "$out"
expect_out "a ticket that needs the lead: blocked with the reason, and the loop goes on" \
  "#$blocked Loop blocked: blocked - asked Q1 about the coin cost; 0 min, \\\$1\.25$" printf '%s\n' "$out"
expect_out "each ticket's line ends with its time and cost (from the JSON result)" \
  "#$first Loop first: done, .*; 0 min, \\\$1\.25$" printf '%s\n' "$out"
expect_out "it ends with a report: what happened, the time and cost in one line" \
  '^Loop report \([0-9-]+ [0-9:]+ UTC, M9\): 1 done, 1 blocked; 0 min, \$2\.50\.$' printf '%s\n' "$out"
expect_out "...the PR to merge, and what it lets run" \
  "^- #$first Loop first: gh pr create --head story/$first-loop-first --fill --body \"Closes #$first\" \(then #$after can run\)$" printf '%s\n' "$out"
expect_out "...the blocked ticket's question to answer, whole (#45)" "^- #$blocked Loop blocked: Q1: How many coins does it cost\? Recommended: 40, as the other chests\.$" printf '%s\n' "$out"
expect_out "...and why it is blocked" "^- #$blocked Loop blocked: asked Q1 about the coin cost$" printf '%s\n' "$out"
expect_out "...what the next run takes" "^Next run: #$later Loop later, then #$limited Loop limited, then #$dirty Loop dirty; waiting for merges: #$after \(needs #$first \(review\)\)\.$" printf '%s\n' "$out"
expect_out "...and where the details are" 'Details: \.ticket-drafts/loop/ \(logs, runs\.jsonl\)' printf '%s\n' "$out"
expect_not "...without each ticket's log or session" 'log \.ticket-drafts|session [0-9a-f-]{36}' sh -c 'printf "%s\n" "$1" | sed -n "/^Loop report/,\$p"' _ "$out"
expect_out "flow loop report shows it again" "^- #$blocked Loop blocked: Q1: How many coins" env PATH="$FC" flow loop report
flow ticket answer "$blocked" Q1 "3 coins" >/dev/null
expect_not "...with what is open now: an answered question is gone" "Q1: How many coins" env PATH="$FC" flow loop report
expect_rc "runs.jsonl: the run's lines share its id, with the branch" 0 python3 -c '
import json
last = json.load(open(".ticket-drafts/loop/last-run.json"))
recs = [json.loads(l) for l in open(".ticket-drafts/loop/runs.jsonl")]
assert last["stopped"] == "reached --max 2" and last["rc"] == 0 and last["cost_usd"] == 2.5, last
assert all(r["run"] == last["run"] for r in recs) and recs[0]["branch"].startswith("story/"), recs'
expect_out "each session gets its own session id" '^--session-id$' cat "$WORK/claude-args"
expect_out "...and gives its result as JSON" '^--output-format$' cat "$WORK/claude-args"
expect_rc "runs.jsonl: one line per run, with result, reason, cost, turns and the session id it ran under" 0 \
  env FIRST="$first" BLOCKED="$blocked" FLOWV="$(flow version)" python3 -c '
import json, os, re
recs = [json.loads(l) for l in open(".ticket-drafts/loop/runs.jsonl")]
ids = [l.strip() for l in open(os.environ["WORK"] + "/claude-args")]
ids = [ids[i + 1] for i, x in enumerate(ids) if x == "--session-id"]
assert [r["ticket"] for r in recs] == [int(os.environ["FIRST"]), int(os.environ["BLOCKED"])], recs
assert [r["result"] for r in recs] == ["done", "blocked"], recs
assert recs[1]["reason"] == "asked Q1 about the coin cost", recs[1]
assert all(r["cost_usd"] == 1.25 and r["turns"] == 12 and r["flow"] == os.environ["FLOWV"] for r in recs), recs
assert [r["session"] for r in recs] == ids and all(re.fullmatch(r"[0-9a-f-]{36}", i) for i in ids), (recs, ids)
assert recs[0]["review"] == "VERDICT: PASS" and recs[0]["status"] == "review" and recs[0]["minutes"] < 1, recs[0]'
expect_rc "...and the reply is kept beside the log" 0 grep -q 'LOOP RESULT: done' .ticket-drafts/loop/$first-*.reply.txt
expect_out "it stops at --max" "^Stopped: reached --max 2\.$" printf '%s\n' "$out"
expect_out "the first ticket is in review" "^#$first +review " flow ticket list
expect_out "the blocked one is blocked" "^#$blocked +blocked " flow ticket list
expect_out "...with its question on the ticket" "Question Q1: How many coins" flow ticket show "$blocked"
expect_out "each session runs /flow:implement N" "^/flow:implement $first$" cat "$WORK/claude-args"
expect_out "...with the unattended rules" "unattended run started by flow loop" cat "$WORK/claude-args"
expect_out "...committing what flow verify rebuilt, never judging its diff by eye (#40)" \
  'Files `flow verify` reports as changed \(rebuilt or regenerated, such as scenes\) are this ticket.s work: commit them with it\. Never judge such a diff by eye, and never restore or discard it' \
  bash -c 'tr "\n" " " <"$1" | tr -s " "' _ "$WORK/claude-args"
expect_out "...one command per call (a chain is denied unless every part is allowed)" 'Run each shell command in its own call' cat "$WORK/claude-args"
expect_out "...recording the decisions a spec left open on the ticket" 'must follow too with `flow ticket decide' cat "$WORK/claude-args"
expect_out "...and the ones that stay inside the ticket in the retro note, for the PR review" 'stays inside this ticket in the retro note as a bullet starting "- Assumption:"' cat "$WORK/claude-args"
expect_out "...editing files without prompts" "^acceptEdits$" cat "$WORK/claude-args"
expect_out "...git commit allowed" '^Bash\(git commit:\*\)$' cat "$WORK/claude-args"
expect_out "...and git commands that only read files (git ls-files, git ls-tree)" '^Bash\(git ls-tree:\*\)$' cat "$WORK/claude-args"
expect_out "...spec approval and PRs denied" '^Bash\(flow ticket approve:\*\)$' cat "$WORK/claude-args"
expect_out "...and answers: a run never confirms its own decisions or answers its own questions" '^Bash\(flow ticket answer:\*\)$' cat "$WORK/claude-args"
expect_out "...a blocked run logs its assumptions (it writes no retro note)" 'log the "- Assumption:" bullets made so far' cat "$WORK/claude-args"
expect_not "...never bypassing permissions" 'bypassPermissions|dangerously' cat "$WORK/claude-args"
expect_not "research is off by default: no web access" '^Web(Search|Fetch)$' cat "$WORK/claude-args"
expect_not "...and no research step" 'Ticket mode for #' cat "$WORK/claude-args"
expect_not "...and no question research without --answer: a question blocks" 'Question mode for #' cat "$WORK/claude-args"
expect_not "...as its own session, not nested in the caller's (CLAUDECODE unset)" '^CLAUDECODE=1$' cat "$WORK/claude-args"
expect_out "...with subagents in the foreground (claude -p kills a background one when the session ends)" \
  '^CLAUDE_CODE_DISABLE_BACKGROUND_TASKS=1$' cat "$WORK/claude-args"
expect_out "...and Bash time limits for a full test run (30 min, 60 at most)" \
  '^BASH_DEFAULT_TIMEOUT_MS=1800000 BASH_MAX_TIMEOUT_MS=3600000$' cat "$WORK/claude-args"
expect_out "...told to wait for its subagents before it ends its turn" 'Never end a turn to wait' cat "$WORK/claude-args"
expect_out "...its drafts' scripts allowed (x* matches any text after x; x:* only a space)" '^Bash\(python3 -I \.ticket-drafts/\*\)$' cat "$WORK/claude-args"
expect_out "...by their absolute path too" "^Bash\(python3 -I $(pwd -P)/\.ticket-drafts/\*\)$" cat "$WORK/claude-args"
expect_not "...never in the :* form, which allowed no script" 'ticket-drafts/:\*' cat "$WORK/claude-args"
expect_out "...run with python too (on Windows often the only name)" '^Bash\(python -I \.ticket-drafts/\*\)$' cat "$WORK/claude-args"
expect_out "...also by their absolute path" "^Bash\(python -I $(pwd -P)/\.ticket-drafts/\*\)$" cat "$WORK/claude-args"
expect_out "...the stack's own commands allowed (flow-demo: dotnet build and test)" '^Bash\(dotnet test:\*\)$' cat "$WORK/claude-args"
expect_out "...told how to run scripts and read files" 'run `python3 -I \.ticket-drafts/<file>\.py` \(never python3 -c' cat "$WORK/claude-args"
flow ticket set "$blocked" todo >/dev/null  # answered above: the next runs would resume it
touch "$WORK/limit-$later"
: >"$WORK/claude-args"
# The clock of the reset time ("Your limit will reset at 5pm."): 17:00 UTC today.
at5=$(python3 -c 'import calendar, time; t = time.gmtime(); print(calendar.timegm((t.tm_year, t.tm_mon, t.tm_mday, 17, 0, 0)))')
expect_out "--wait: at the usage limit it waits for the reset its message names, then resumes the ticket" \
  "^#$later: usage limit reached; it resets at 17:00, waiting 0 min, then resuming it \(1/10\)$" \
  env PATH="$FC" TZ=UTC FLOW_LOOP_NOW="$at5" FLOW_LOOP_WAIT=0 BASH_MAX_TIMEOUT_MS=5400000 flow loop M9 --max 1 --wait --research
# The reset time from each form of the limit's message: seconds from now, and the time here (TZ=UTC).
lr() { printf '%s\n' "$1" >"$WORK/limit.log"; env TZ=UTC FLOW_LOOP_NOW="$((at5 - 5 * 3600))" python3 -I "$FLOW/scripts/limit-reset.py" "$WORK/limit.log"; }
expect_out "limit-reset: a time of day, in the zone it names" '^9600 14:40$' lr "You've hit your 5-hour limit · resets 5:40pm (Europe/Istanbul)"
expect_out "...without a zone, local time" '^18000 17:00$' lr "Claude usage limit reached. Your limit will reset at 5pm."
expect_out "...24-hour time" '^3600 13:00$' lr "Limit reached · resets 13:00"
expect_out "...a time already past is tomorrow's" '^79200 [A-Z][a-z]{2} [0-9]{2} 10:00$' lr "resets 10am (UTC)"
expect_out "...unless it passed in the last hour (the reset came)" '^-3600 11:00$' lr "resets 11am (UTC)"
expect_out "...a date (a weekly limit)" '^-?[0-9]+ Mar 03 09:00$' lr "You've hit your weekly limit · resets Mar 3, 9am (UTC)"
expect_out "...a Unix time" '^600 12:10$' lr "Claude AI usage limit reached|$((at5 - 5 * 3600 + 600))"
expect_out "...a zone this machine does not know: local time" '^7200 14:00$' lr "resets 2pm (Mars/Olympus)"
expect_out "...nothing without a time" '^$' lr "Claude usage limit reached. Try again later (resets 5)."
expect_out "...from a JSON result, its result only" '^1800 12:30$' lr '{"type": "result", "is_error": true, "result": "resets 12:30pm", "session_id": "resets 9am"}'
expect_out "Bash time limits set in the environment are kept" '^BASH_DEFAULT_TIMEOUT_MS=1800000 BASH_MAX_TIMEOUT_MS=5400000$' cat "$WORK/claude-args"
expect_out "...which then finishes" "^#$later +review " flow ticket list
expect_out "runs.jsonl has the stop at the usage limit and the run that finished" '^usage-limit done$' \
  env LATER="$later" python3 -c '
import json, os; print(" ".join(r["result"] for r in map(json.loads, open(".ticket-drafts/loop/runs.jsonl")) if r["ticket"] == int(os.environ["LATER"])))'
expect_out "--research: the session gets the research step for its ticket" "Ticket mode for #$later" cat "$WORK/claude-args"
expect_out "...through the researcher subagent only" 'Never search or fetch the web' cat "$WORK/claude-args"
expect_out "...with web access allowed" '^WebFetch$' cat "$WORK/claude-args"
expect_out "...and the spec winning over the notes" 'the spec, the design docs, the data and the lead' cat "$WORK/claude-args"
expect_out "the researcher has a ticket mode that writes only its notes" 'Write only the output path \(never REFERENCES\.md' \
  cat "$FLOW/agents/researcher.md"
git switch -q main
# Claude Code 2 at the limit: a JSON result with "is_error": true, "api_error": "usage_limit_reached" and
# "resets 4:40pm (Europe/Istanbul)", exit 1, after the session claimed the ticket (#34: taken for a failed run).
echo json >"$WORK/limit-$limited"
: >"$WORK/claude-args"
at440=$(python3 -c 'import calendar, time; t = time.gmtime(); print(calendar.timegm((t.tm_year, t.tm_mon, t.tm_mday, 13, 40, 0)))')
out=$(env PATH="$FC" TZ=UTC FLOW_LOOP_NOW=$((at440 - 3600)) FAKE_CLAUDE_PLAN="$limited=limit-wip" flow loop M9 --max 1 2>&1); rc=$?
expect_rc "without --wait the usage limit stops the loop" 0 test "$rc" -eq 1
expect_out "...and the report says so" "^Interrupted by the usage limit \(the next run resumes it\): #$limited$" printf '%s\n' "$out"
expect_out "...with the reset time here (4:40pm in Istanbul is 13:40 UTC)" "run flow loop again after it resets \(at 13:40\); it resumes #$limited" printf '%s\n' "$out"
expect_not "...not as a run that did not finish (no rescue session)" 'ended without finishing' cat "$WORK/claude-args"
expect_out "...leaving the ticket's work on its branch" "^\?\? wip-$limited\.txt$" git status --porcelain
echo json >"$WORK/limit-$limited"
out=$(env PATH="$FC" TZ=UTC FLOW_LOOP_NOW=$((at440 - 7 * 3600)) FLOW_LOOP_WAIT=0 FAKE_CLAUDE_PLAN="$limited=limit-wip" flow loop M9 --max 1 --wait 2>&1); rc=$?
expect_rc "--wait with a reset more than 6 h away (a weekly limit) stops too" 0 test "$rc" -eq 1
expect_out "...saying when it resets" "usage limit reached during #$limited; it resets at 13:40, more than 6 h away \(--wait waits less\): run flow loop again then" printf '%s\n' "$out"
out=$(env PATH="$FC" FAKE_CLAUDE_PLAN="$limited=limit-wip" flow loop M9 --max 1 2>&1)
expect_not "two stops at the usage limit are not two failed runs (it is not set aside)" 'set aside' printf '%s\n' "$out"
expect_out "rerun: it resumes the unfinished ticket despite its uncommitted work" "#$limited Loop limited: done" printf '%s\n' "$out"
expect_out "without a JSON result a ticket's line has the time only" "#$limited Loop limited: done, .*; 0 min$" printf '%s\n' "$out"
expect_rc "...and commits that work" 0 git cat-file -e "HEAD:wip-$limited.txt"
git switch -q main
: >"$WORK/claude-args"
out=$(env PATH="$FC" FAKE_CLAUDE_PLAN="$dirty=dirty" flow loop M9 2>&1); rc=$?
expect_out "untracked files a finished run left are moved aside, kept (#54)" \
  "^#$dirty: moved the untracked files its run left \(stray-$dirty\.txt\) to \.ticket-drafts/loop/leftovers/$dirty-[0-9-]+/, so the next ticket starts clean$" \
  printf '%s\n' "$out"
expect_out "...so the ticket is done" "^#$dirty Loop dirty: done" printf '%s\n' "$out"
expect_rc "...the file kept there" 0 bash -c 'test -f .ticket-drafts/loop/leftovers/"$1"-*/stray-"$1".txt' _ "$dirty"
expect_rc "...and gone from the checkout" 1 test -e "stray-$dirty.txt"
expect_not "...with no session asked to save its work" 'ended without finishing' cat "$WORK/claude-args"
expect_rc "...and the loop goes on: exit 0" 0 test "$rc" -eq 0
expect_out "...noted on the ticket, with what to do if one is its work" \
  "Loop: the run left untracked files in the checkout \(stray-$dirty\.txt\)\. They were moved to .*move it back and commit it" \
  flow ticket show "$dirty"
expect_out "...listed in the report" "^- #$dirty Loop dirty: \.ticket-drafts/loop/leftovers/$dirty-[0-9-]+/$" printf '%s\n' "$out"
expect_out "...and recorded" "^done \.ticket-drafts/loop/leftovers/$dirty-" env DIRTY="$dirty" python3 -c '
import json, os; r = [r for r in map(json.loads, open(".ticket-drafts/loop/runs.jsonl")) if r["ticket"] == int(os.environ["DIRTY"])][-1]; print(r["result"], r.get("leftovers"))'
rm -rf .ticket-drafts/loop/leftovers && rm -f "stray-$dirty.txt" && git switch -q main
pr_ticket=$(newnum "Loop with a PR")
NUMS="$pr_ticket" python3 -c '
import json, os; p = os.environ["FAKE_GH_STATE"]; s = json.load(open(p))
for i in s["issues"]:
    if i["number"] == int(os.environ["NUMS"]): i["milestone"] = {"title": "M9"}
json.dump(s, open(p, "w"))'
flow ticket set "$pr_ticket" ready >/dev/null
printf 'loop.pr=open\nloop.research=on\n' >>.flow/config && git commit -qm "Open PRs from the loop" .flow/config
expect_out "dry run: research on from loop.research=on" "research: on" env PATH="$FC" flow loop M9 --dry-run
: >"$WORK/claude-args"
out=$(env PATH="$FC" FAKE_CLAUDE_PLAN="$pr_ticket=decided" flow loop M9 --max 1 2>&1)
expect_out "loop.pr=open: it opens the PR" "#$pr_ticket Loop with a PR: done, .* PR https://github.com/acme/game/pull/[0-9]+" printf '%s\n' "$out"
expect_out "a run that recorded decisions says so on its line" "#$pr_ticket Loop with a PR: done, .*; 1 decision\(s\) for the lead; 0 min$" printf '%s\n' "$out"
expect_out "...and the report lists them to decide" "^- #$pr_ticket Loop with a PR: D1: Panels slide in from the right \(same as the shop\)$" printf '%s\n' "$out"
expect_out "...with how" '^Decide \(/flow:answer N D1 ok' printf '%s\n' "$out"
expect_out "...and the lead points of its retro note" "^- #$pr_ticket Loop with a PR: L1: Is the shop button big enough\?$" printf '%s\n' "$out"
expect_out "...and the opened PR to merge" "^- #$pr_ticket Loop with a PR: https://github.com/acme/game/pull/[0-9]+$" printf '%s\n' "$out"
expect_out "...and runs.jsonl counts them" '^1$' env PR="$pr_ticket" python3 -c '
import json, os; print([r for r in map(json.loads, open(".ticket-drafts/loop/runs.jsonl")) if r["ticket"] == int(os.environ["PR"])][-1]["decisions"])'
expect_rc "...that closes the ticket" 0 python3 -c '
import json, os; s = json.load(open(os.environ["FAKE_GH_STATE"])); assert any(p.get("body") == "Closes #'"$pr_ticket"'" for p in s["prs"])'
expect_out "loop.research=on: research without the flag" "Ticket mode for #$pr_ticket" cat "$WORK/claude-args"
git switch -q main
grep -v '^loop\.' .flow/config >.flow/config.tmp && mv .flow/config.tmp .flow/config && git commit -qm "No loop settings" .flow/config
# depends on it goes on in the same run
ma=$(newnum "Loop merges first") && mb=$(newnum "Loop merges second" "$ma") && mc=$(newnum "Loop cannot merge")
NUMS="$ma $mb $mc" python3 -c '
import json, os; p = os.environ["FAKE_GH_STATE"]; s = json.load(open(p)); ns = list(map(int, os.environ["NUMS"].split()))
for i in s["issues"]:
    if i["number"] in ns[:2]: i["milestone"] = {"title": "M6"}
    if i["number"] == ns[2]: i["milestone"] = {"title": "M5"}
json.dump(s, open(p, "w"))'
for n in "$ma" "$mb" "$mc"; do flow ticket set "$n" ready >/dev/null; done
printf 'loop.merge=fast\n' >>.flow/config
expect_rc "loop.merge takes merge, squash or rebase" 1 env PATH="$FC" flow loop M6 --dry-run
expect_in "...saying so" 'loop.merge= takes merge, squash or rebase' env PATH="$FC" flow loop M6 --dry-run
sedi '/^loop\.merge=/d' .flow/config
printf 'loop.merge=squash\n' >>.flow/config && git commit -qm "The loop merges" .flow/config
expect_out "dry run: PRs opened and merged by the loop" 'PRs: opened for each finished ticket and merged by the loop \(loop\.merge=squash\)' env PATH="$FC" flow loop M6 --dry-run
out=$(env PATH="$FC" flow loop M6 --max 2 2>&1)
expect_out "a finished ticket's PR is merged" "#$ma Loop merges first: done, .* PR https://github.com/acme/game/pull/[0-9]+, merged \(squash\)" printf '%s\n' "$out"
expect_out "...so the ticket that depends on it runs in the same run" "#$mb Loop merges second: done, .*, merged \(squash\)" printf '%s\n' "$out"
expect_out "...the report lists them as merged" '^Merged by the loop \(loop\.merge; each PR closed its ticket\):$' printf '%s\n' "$out"
expect_not "...with nothing left to merge" '^Merge \(each PR closes its ticket\):' printf '%s\n' "$out"
expect_out "...merged the way loop.merge says, and the ticket closed" '^squash CLOSED$' env MA="$ma" python3 -c '
import json, os; s = json.load(open(os.environ["FAKE_GH_STATE"])); n = int(os.environ["MA"])
p = [p for p in s["prs"] if p.get("body") == "Closes #%d" % n][-1]; i = [i for i in s["issues"] if i["number"] == n][0]
print(p.get("mergedBy"), i["state"])'
expect_out "...noted on the ticket" "Loop: merged https://github.com/acme/game/pull/[0-9]+ \(squash, loop\.merge\)" flow ticket show "$ma"
expect_out "...and runs.jsonl records it" '^True$' env MA="$ma" python3 -c '
import json, os; print([r for r in map(json.loads, open(".ticket-drafts/loop/runs.jsonl")) if r["ticket"] == int(os.environ["MA"])][-1].get("merged"))'
git switch -q main
# A verify that could not run (3) proves nothing: no merge. verify test still runs after a check that could not.
cp .flow/config "$WORK/config-before-3"
NOVERIFY=$(newnum "Loop cannot verify")
flow ticket set "$NOVERIFY" ready >/dev/null
first_stack=$(flow stack list | head -n1)
printf '%s.check=exit 3\n%s.test=echo tests-ran\n' "$first_stack" "$first_stack" >>.flow/config && git commit -qm "A check that cannot run" .flow/config
git pull -q --no-rebase --no-edit origin main && git push -q origin main
out=$(env FLOW_LOOP_VERIFY= PATH="$FC" flow loop --only "$NOVERIFY" --max 1 2>&1)
expect_out "a ticket the loop could not verify is not merged" "#$NOVERIFY Loop cannot verify: done, .*could not run here: log .*, not merged: the loop's own tests could not run" printf '%s\n' "$out"
expect_in "...its tests ran all the same" 'tests-ran' bash -c 'cat .ticket-drafts/loop/*-verify.log'
git switch -q main
cp "$WORK/config-before-3" .flow/config && git commit -qm "The check runs again" .flow/config
git pull -q --no-rebase --no-edit origin main && git push -q origin main
out=$(env PATH="$FC" FAKE_GH_MERGE_FAIL="Pull request is not mergeable: the base branch policy prohibits the merge" flow loop M5 --max 1 2>&1)
expect_out "a PR GitHub refuses to merge (a required check)" "#$mc Loop cannot merge: done, .*, not merged: Pull request is not mergeable: the base branch policy prohibits the merge" printf '%s\n' "$out"
expect_out "...waits for the lead in the report" "^- #$mc Loop cannot merge: https://github.com/acme/game/pull/[0-9]+$" printf '%s\n' "$out"
git switch -q main
grep -v '^loop\.' .flow/config >.flow/config.tmp && mv .flow/config.tmp .flow/config && git commit -qm "No loop settings" .flow/config
bo=$(newnum "Loop blocked once") && ub=$(newnum "Loop unblocks") && ra=$(newnum "Loop researched")
NUMS="$bo $ub $ra" python3 -c '
import json, os; p = os.environ["FAKE_GH_STATE"]; s = json.load(open(p)); ns = set(map(int, os.environ["NUMS"].split()))
for i in s["issues"]:
    if i["number"] in ns: i["milestone"] = {"title": "M7"}
json.dump(s, open(p, "w"))'
for n in "$bo" "$ub" "$ra"; do flow ticket set "$n" ready >/dev/null; done
expect_out "dry run: questions wait for the lead by default" 'questions: the ticket waits for the lead \(--answer or loop\.questions=research' env PATH="$FC" flow loop M7 --dry-run
expect_out "...--answer: research answers them" 'questions: answered by research \(similar products, or the web\)' env PATH="$FC" flow loop M7 --dry-run --answer
echo "loop.questions=research" >>.flow/config && git commit -qm "Research answers questions" .flow/config
expect_out "...and so does loop.questions=research" 'questions: answered by research' env PATH="$FC" flow loop M7 --dry-run
grep -v '^loop\.' .flow/config >.flow/config.tmp && mv .flow/config.tmp .flow/config && git commit -qm "Questions wait for the lead" .flow/config
: >"$WORK/claude-args"
out=$(env PATH="$FC" FAKE_CLAUDE_PLAN="$bo=blocked-once $ub=unblock-$bo $ra=researched" flow loop M7 --max 4 --answer 2>&1)
expect_out "a ticket that blocks: the loop goes on" "^#$bo Loop blocked once: blocked - asked Q1" printf '%s\n' "$out"
expect_out "...and once the lead unblocks it during the run, it runs again" "^#$bo Loop blocked once: done, story/$bo-" printf '%s\n' "$out"
expect_not "...instead of stopping as next again" 'is next again after its run' printf '%s\n' "$out"
expect_out "--answer: the session gets the question research rules" "Question mode for #$ra" cat "$WORK/claude-args"
expect_out "...recording the answer as a researched decision" "flow ticket decide $ra --researched" cat "$WORK/claude-args"
expect_out "...through the researcher only, with web access" '^WebSearch$' cat "$WORK/claude-args"
expect_out "...and still blocking when research finds no fitting answer" 'When the researcher finds no fitting' cat "$WORK/claude-args"
expect_out "a question open on a related ticket is not asked again" 'asked again: refer to it' cat "$WORK/claude-args"
expect_out "decide --researched marks the decision" "^#$ra D1 \[proposed\] \[researched\] How many coins does a chest cost\? -> 50" flow ticket decisions
expect_out "the report lists the researched answers the loop went on with, and what is built on them" \
  "^- #$ra Loop researched: D1: How many coins does a chest cost\? -> 50 \(rivals charge 40-60; confidence high\) \[its spec and code use it: check before merging\]$" printf '%s\n' "$out"
expect_out "...in their own section" '^Researched \(the loop answered these questions itself' printf '%s\n' "$out"
expect_rc "...lowest confidence first" 0 awk '/^- #[0-9]+ Loop researched: D2: How long/ { low = NR } /^- #[0-9]+ Loop researched: D1: How many/ { high = NR }
  END { exit !(low && high && low < high) }' <<<"$out"
expect_rc "...before the PRs to merge" 0 awk '/^Researched / { r = NR } /^Merge / { m = NR } END { exit !(r && m && r < m) }' <<<"$out"
expect_out "...whose line says which researched answers to check first" \
  "^- #$ra Loop researched: .* \(built on researched D1, D2: check them first\)$" printf '%s\n' "$out"
expect_out "the session records each answer with its confidence" 'why, in one line>; confidence <high, medium or' cat "$WORK/claude-args"
expect_not "...not among the other decisions" '^Decide ' printf '%s\n' "$out"
expect_out "flow ticket context lists the open questions of related tickets" "^## Open questions of related tickets$" flow ticket context "$ra"
expect_out "...with the ticket and the id" "^- #$bo Loop blocked once: Q1: How many coins does it cost\? Recommended: 40, as the other chests\.$" flow ticket context "$ra"
expect_not "...not its own" "^- #$ra " sh -c "flow ticket context $ra | sed -n '/^## Open questions of related/,/^## /p'"
git switch -q main
# When nobody watches: hangs, API errors, unfinished runs, machine problems, denied commands, a done that is not.
mk8() { local t; t=$(newnum "$1") && N="$t" python3 -c '
import json, os; p = os.environ["FAKE_GH_STATE"]; s = json.load(open(p))
for i in s["issues"]:
    if i["number"] == int(os.environ["N"]): i["milestone"] = {"title": "M8"}
json.dump(s, open(p, "w"))' && flow ticket set "$t" ready >/dev/null && echo "$t"; }
last_run() { T="$1" python3 -c '
import json, os; r = [r for r in map(json.loads, open(".ticket-drafts/loop/runs.jsonl")) if r["ticket"] == int(os.environ["T"])][-1]
print(r["result"], r.get("attempts"), r["reason"])'; }
expect_out "dry run: the time limit, retries and the loop's own check" 'each session: at most 120 min, 2 retries after an API or network error' env PATH="$FC" flow loop M8 --dry-run
expect_out "...and what done means" "done means: the loop's own flow verify check and test pass and every acceptance criterion is ticked" env FLOW_LOOP_VERIFY= PATH="$FC" flow loop M8 --dry-run
expect_rc "--budget takes an amount" 1 env PATH="$FC" flow loop M8 --budget lots
echo "loop.ticket_minutes=soon" >>.flow/config
expect_in "loop.ticket_minutes= takes minutes" 'loop.ticket_minutes= takes a number of minutes' env PATH="$FC" flow loop M8 --dry-run
grep -v '^loop\.' .flow/config >.flow/config.tmp && mv .flow/config.tmp .flow/config
hang=$(mk8 "Loop hangs")
: >"$WORK/claude-args"
out=$(env PATH="$FC" FAKE_CLAUDE_PLAN="$hang=hang" FLOW_LOOP_TICKET_SECONDS=2 flow loop M8 --max 1 2>&1)
expect_out "a session that hangs is stopped at the time limit" "#$hang: did not finish cleanly \(stopped at the 120 min time limit" printf '%s\n' "$out"
expect_out "...asked once to save its work, and ends blocked" "#$hang Loop hangs: blocked - stopped before the tests were green \(saved by the rescue\); 2 sessions" printf '%s\n' "$out"
expect_out "...through its own session" "^--resume$" cat "$WORK/claude-args"
expect_out "...with its work committed and pushed" "WIP Loop \(#$hang\)" git log -1 --format=%s "story/$hang-loop-hangs"
expect_out "...recorded as blocked after 2 sessions" '^blocked 2 stopped before the tests were green' last_run "$hang"
expect_out "...the rescue commits files flow verify rebuilt with the finished work, never discarding them (#40)" \
  'Files flow verify rebuilt and reported as changed \(such as scenes\) are part of that work: commit them in a new commit and push; never restore or discard them' \
  bash -c 'tr "\n" " " <"$1" | tr -s " "' _ "$WORK/claude-args"
expect_rc "...and the hung session's processes are gone, also one that ignores TERM" 1 pgrep -f "sleep 3[78]\\.$SLEEP_TAG\$"
git switch -q main
over=$(mk8 "Loop overloaded")
: >"$WORK/claude-args"
out=$(env PATH="$FC" FAKE_CLAUDE_PLAN="$over=overloaded" FLOW_LOOP_RETRY_WAIT=0 flow loop M8 --max 1 2>&1)
expect_out "an API error is retried in the same session" "#$over: API or network error; retrying in 0 s \(1/2\)" printf '%s\n' "$out"
expect_out "...which then finishes" "#$over Loop overloaded: done, .*; 2 sessions, 0 min$" printf '%s\n' "$out"
expect_out "...told where it stopped" 'previous turn stopped on an API or network error' cat "$WORK/claude-args"
git switch -q main
echo "loop.retries=0" >>.flow/config && git commit -qm "No retries" .flow/config
over2=$(mk8 "Loop overloaded again")
out=$(env PATH="$FC" FAKE_CLAUDE_PLAN="$over2=overloaded" FLOW_LOOP_RETRY_WAIT=0 flow loop M8 --max 1 2>&1)
expect_not "loop.retries=0: no retry" 'retrying in' printf '%s\n' "$out"
flow ticket set "$over2" todo >/dev/null
grep -v '^loop\.' .flow/config >.flow/config.tmp && mv .flow/config.tmp .flow/config && git commit -qm "Retries back" .flow/config
git switch -q main
crash1=$(mk8 "Loop crash one") && after_crash=$(mk8 "Loop after crashes")
: >"$WORK/claude-args"
out=$(env PATH="$FC" FAKE_CLAUDE_PLAN="$crash1=crash" flow loop M8 2>&1); rc=$?
expect_out "a session that failed before it started (not logged in, an unknown flag) stops the loop as before" \
  "#$crash1 did not finish cleanly: see what it did" printf '%s\n' "$out"
expect_rc "...with exit 1" 0 test "$rc" -eq 1
expect_out "...leaving the ticket as it was" "^#$crash1 +ready " flow ticket list
expect_not "...with no rescue of a session that does not exist" '^--resume$' cat "$WORK/claude-args"
expect_not "...and nothing after it" "#$after_crash Loop after crashes: implementing" printf '%s\n' "$out"
expect_out "...recorded as not started" '^not-started ' last_run "$crash1"
env PATH="$FC" FAKE_CLAUDE_PLAN="$crash1=crash" flow loop M8 >/dev/null 2>&1
out=$(env PATH="$FC" flow loop M8 --max 1 2>&1)
expect_out "...so runs that never started do not set the ticket aside: once Claude Code works, it runs" "#$crash1 Loop crash one: done" printf '%s\n' "$out"
git switch -q main
for t in "$crash1" "$after_crash"; do flow ticket set "$t" todo >/dev/null; done
nores1=$(mk8 "Loop no result one") && nores2=$(mk8 "Loop no result two")
out=$(env PATH="$FC" FAKE_CLAUDE_JSON=1 FAKE_CLAUDE_PLAN="$nores1=noresult $nores2=noresult" flow loop M8 2>&1); rc=$?
expect_out "a session that ran but ended without a result, in a clean checkout, is set aside and the loop goes on" \
  "#$nores1 Loop no result one: not finished \(.*without a result\)" printf '%s\n' "$out"
expect_out "...set to blocked" "^#$nores1 +blocked " flow ticket list
expect_out "...but two such runs in a row stop it (more likely Claude Code or the machine)" 'two tickets in a row did not finish' printf '%s\n' "$out"
expect_rc "...with exit 1" 0 test "$rc" -eq 1
expect_not "...before the next ticket" "#$after_crash Loop after crashes: implementing" printf '%s\n' "$out"
for t in "$nores1" "$nores2"; do flow ticket set "$t" todo >/dev/null; done
git switch -q main
# A run that did not finish and left untracked files the rescue did not save: they are moved aside, the ticket is
# set blocked with where they are, and the loop goes on (#54). It stopped there before.
mkm() { local t; t=$(newnum "$2") && N="$t" M="$1" python3 -c '
import json, os; p = os.environ["FAKE_GH_STATE"]; s = json.load(open(p))
for i in s["issues"]:
    if i["number"] == int(os.environ["N"]): i["milestone"] = {"title": os.environ["M"]}
json.dump(s, open(p, "w"))' && flow ticket set "$t" ready >/dev/null && echo "$t"; }
sf=$(mkm M10 "Loop stray fail") && sn=$(mkm M10 "Loop after stray")
out=$(env PATH="$FC" FAKE_CLAUDE_JSON=1 FAKE_CLAUDE_PLAN="$sf=strayfail" flow loop M10 --max 2 2>&1); rc=$?
expect_out "a run that did not finish and left untracked files: they are moved aside" \
  "^#$sf: moved the untracked files its run left \(stray-$sf\.txt\) to \.ticket-drafts/loop/leftovers/$sf-[0-9-]+/" printf '%s\n' "$out"
expect_out "...after the session was asked to save its work" "^#$sf: did not finish cleanly" printf '%s\n' "$out"
expect_out "...its line says where they are" "^#$sf Loop stray fail: not finished \(.*its untracked files were moved to \.ticket-drafts/loop/leftovers/$sf-" \
  printf '%s\n' "$out"
expect_out "...set to blocked" "^#$sf +blocked " flow ticket list
expect_out "...and the loop goes on with the next ticket" "^#$sn Loop after stray: done" printf '%s\n' "$out"
expect_rc "...exit 0" 0 test "$rc" -eq 0
expect_out "...the report lists it as not finished" "^- #$sf Loop stray fail: .*its untracked files were moved to" printf '%s\n' "$out"
expect_out "...and as moved aside" "^- #$sf Loop stray fail: \.ticket-drafts/loop/leftovers/$sf-[0-9-]+/$" printf '%s\n' "$out"
expect_out "...with the half-done file kept" '^half done' bash -c 'cat .ticket-drafts/loop/leftovers/"$1"-*/stray-"$1".txt' _ "$sf"
rm -f "stray-$sf.txt" && git switch -q main
rm -rf .ticket-drafts/loop/leftovers
for t in "$sf" "$sn"; do flow ticket set "$t" todo >/dev/null; done
# A ticket that ran in this run and is next again (set back to ready meanwhile) is skipped; the run goes on with
# the others (#54). It stopped there before.
na=$(mkm M11 "Loop again A") && nb=$(mkm M11 "Loop again B") && nc=$(mkm M11 "Loop again C")
: >"$WORK/claude-args"
out=$(env PATH="$FC" FAKE_CLAUDE_PLAN="$nb=unblock-$na" flow loop M11 --max 5 2>&1); rc=$?
expect_out "a ticket next again after its run is skipped" \
  "^#$na: next again after its run in this run \(status ready\): skipped, so it does not run twice$" printf '%s\n' "$out"
expect_out "...and the run goes on with the others" "^#$nc Loop again C: done" printf '%s\n' "$out"
expect_out "...it ran once" '^1$' grep -c "^/flow:implement $na$" "$WORK/claude-args"
expect_out "...the run ends when nothing else is left, naming it for the next run" \
  "^Stopped: nothing left to implement in M11 \(but #$na, which ran in this run already: the next run takes them\)\.$" printf '%s\n' "$out"
expect_rc "...exit 0" 0 test "$rc" -eq 0
for t in "$na" "$nb" "$nc"; do flow ticket set "$t" todo >/dev/null; done
git switch -q main
# --watch: after a run the loop waits for the lead instead of exiting; an answer lets the blocked ticket go on and
# the next run starts by itself (#44, #54). loop.notify= tells the lead, with .env's FLOW_NOTIFY_* variables.
until_watching() { for k in $(seq 1 120); do flow loop status 2>/dev/null | grep -q '^flow loop: watching' && return 0; sleep 0.5; done; }
NOTIFY='{ echo "== $FLOW_LOOP_EVENT|$FLOW_LOOP_SUMMARY|$FLOW_LOOP_RC|${FLOW_NOTIFY_TOKEN:-}"; cat; } >>"$WORK/notified"'
wa=$(mkm M12 "Loop watch A") && wc=$(mkm M12 "Loop watch C")
printf 'OTHER_KEY=secret\nexport FLOW_NOTIFY_TOKEN="tok en"\n' >.env
: >"$WORK/notified"
env PATH="$FC" FAKE_CLAUDE_PLAN="$wc=blocked-once" FLOW_LOOP_WATCH_SECONDS=1 FLOW_LOOP_WATCH_IDLE=12 FLOW_LOOP_NOTIFY="$NOTIFY" \
  flow loop M12 --watch >"$WORK/watch.out" 2>&1 &
lp=$!
until_watching
flow loop status >"$WORK/watch-status" 2>&1
sleep 1  # the answer comes after the block, in GitHub's time (seconds)
flow ticket answer "$wc" Q1 "40" >/dev/null
wait "$lp"; rc=$?
expect_out "--watch: after its run the loop waits for the lead instead of exiting" \
  "^flow loop: watching: waiting for answers on #$wc\. It checks every 1 s and starts the next run$" cat "$WORK/watch.out"
expect_out "...flow loop status says so" \
  "^flow loop: watching in this checkout \(pid $lp\) since [0-9]+:[0-9]+, M12; 1 run\(s\), \\\$0\.00 so far\.$" cat "$WORK/watch-status"
expect_out "...what it waits for" "^Now: waiting for answers on #$wc\.$" cat "$WORK/watch-status"
expect_out "...and when it checks again" "^Next check at [0-9]+:[0-9]+; the watch ends at [0-9]+:[0-9]+ if no run starts by then\.$" cat "$WORK/watch-status"
expect_out "the lead's answer lets the ticket go on: the next run starts by itself" \
  "^flow loop: #$wc Loop watch C can go on: run 2 of the watch starts\.$" cat "$WORK/watch.out"
expect_out "...and resumes it" "^#$wc Loop watch C: done" cat "$WORK/watch.out"
expect_out "...each run with its own report" '^2$' grep -c '^Loop report' "$WORK/watch.out"
expect_out "the watch ends after loop.watch_hours= without a run" \
  "^flow loop: the watch ended after 2 run\(s\): no ticket could go on for 12 s \(loop\.watch_hours=12\)\.$" cat "$WORK/watch.out"
expect_rc "...exit 0" 0 test "$rc" -eq 0
expect_out "...which flow loop status says" "^Watch: 2 run\(s\) from [0-9]+:[0-9]+, \\\$0\.00; ended: no ticket could go on for 12 s" flow loop status
expect_out "loop.notify: run when the watch waits, with a one-line summary and .env's FLOW_NOTIFY_* variables" \
  "^== waiting\|$(basename "$PWD"): 1 done, 1 blocked; 0 min\. Waiting for answers on #$wc\.\|0\|tok en$" cat "$WORK/notified"
expect_out "...the report on stdin" "^Watching: waiting for answers on #$wc\.$" cat "$WORK/notified"
expect_out "...and when the watch ends" "^== ended\|$(basename "$PWD"): The watch ended: no ticket could go on for 12 s" cat "$WORK/notified"
expect_out "...three times in all" '^3$' grep -c '^== ' "$WORK/notified"
expect_not "...no other .env variable" 'secret' cat "$WORK/notified"
rm -f .env
git switch -q main
# A run of --max tickets is followed by the next one at once; nobody is told until the watch waits.
m1=$(mkm M13 "Loop watch max one") && m2=$(mkm M13 "Loop watch max two")
: >"$WORK/notified"
out=$(env PATH="$FC" FLOW_LOOP_WATCH_SECONDS=1 FLOW_LOOP_WATCH_IDLE=2 FLOW_LOOP_NOTIFY="$NOTIFY" flow loop M13 --watch --max 1 2>&1); rc=$?
expect_out "--watch --max 1: each run takes one ticket" '^2$' grep -c '^Stopped: reached --max 1\.$' <<<"$out"
expect_out "...and the next run starts at once" "^flow loop: #$m2 Loop watch max two can go on: run 2 of the watch starts\.$" printf '%s\n' "$out"
expect_out "...waiting only after the last" '^1$' grep -c '^flow loop: watching: ' <<<"$out"
expect_out "...nobody told before" '^== waiting\|.*: 1 done; 0 min\. Waiting for an answer, a merge or a ticket set ready\.\|0\|$' head -n1 "$WORK/notified"
expect_out "...told when it waits and when it ends" '^2$' grep -c '^== ' "$WORK/notified"
git switch -q main
# flow loop stop while the watch waits ends it at once; a run that took nothing and a stop by hand tell nobody.
mt=$(mkm M14 "Loop watch nothing") && flow ticket set "$mt" todo >/dev/null
: >"$WORK/notified"
env PATH="$FC" FLOW_LOOP_WATCH_SECONDS=1 FLOW_LOOP_NOTIFY="$NOTIFY" flow loop M14 --watch >"$WORK/watch.out" 2>&1 &
lp=$!
until_watching
expect_in "a second run is refused while the watch waits, saying so" "^flow loop: the loop is watching in this checkout \(pid $lp\)" \
  env PATH="$FC" flow loop M14 --dry-run
expect_out "flow loop stop while the watch waits" '^flow loop: stop requested\. No run is going \(the loop is watching' flow loop stop
wait "$lp"; rc=$?
expect_out "...ends the watch" "^flow loop: the watch ended after 1 run\(s\): stopped by flow loop stop\.$" cat "$WORK/watch.out"
expect_rc "...exit 0" 0 test "$rc" -eq 0
expect_rc "...nobody told" 1 test -s "$WORK/notified"
env PATH="$FC" FLOW_LOOP_WATCH_SECONDS=1 flow loop M14 --watch >"$WORK/watch.out" 2>&1 &
lp=$!
until_watching
expect_out "flow loop stop --now while the watch waits" '^flow loop: the watch ended \(no run was going\)\.' flow loop stop --now
wait "$lp"; rc=$?
expect_out "...it ends at once" "^flow loop: the watch ended: stopped by flow loop stop --now, after 1 run\(s\)\." cat "$WORK/watch.out"
expect_rc "...exit 130" 0 test "$rc" -eq 130
expect_out "...status says so" "^Watch: 1 run\(s\) from [0-9]+:[0-9]+, \\\$0\.00; ended: stopped by flow loop stop --now\.$" flow loop status
# The watch ends when every ticket of the milestone is done (its PR merged).
flow ticket set "$mt" ready >/dev/null
env PATH="$FC" FLOW_LOOP_WATCH_SECONDS=1 flow loop M14 --watch >"$WORK/watch.out" 2>&1 &
lp=$!
until_watching
gh issue close "$mt" >/dev/null
wait "$lp"; rc=$?
expect_out "the watch ends once every ticket of the milestone is done (merged)" \
  "^flow loop: the watch ended after 1 run\(s\): every ticket in M14 is done\.$" cat "$WORK/watch.out"
expect_rc "...exit 0" 0 test "$rc" -eq 0
git switch -q main
# A run that stops for what a person has to fix ends the watch, and tells the lead.
s1=$(mkm M15 "Loop watch setup one") && s2=$(mkm M15 "Loop watch setup two")
: >"$WORK/notified"
out=$(env PATH="$FC" FAKE_CLAUDE_PLAN="$s1=setup $s2=setup" FLOW_LOOP_WATCH_SECONDS=1 FLOW_LOOP_NOTIFY="$NOTIFY" flow loop M15 --watch 2>&1); rc=$?
expect_out "a run that stops for what a person has to fix ends the watch" \
  "^flow loop: the watch ended after 1 run\(s\): the run stopped: two tickets were blocked by this machine" printf '%s\n' "$out"
expect_rc "...exit 1" 0 test "$rc" -eq 1
expect_out "...and tells the lead, with the report" "^== ended\|.*: 0 done, 2 blocked; 0 min\. The watch ended: the run stopped: two tickets were blocked by this machine.*\|1\|$" cat "$WORK/notified"
expect_out "...(the report)" "^- #$s1 Loop watch setup one: setup: flow verify could not run" cat "$WORK/notified"
for t in "$s1" "$s2"; do flow ticket set "$t" todo >/dev/null; done
git switch -q main
# Without --watch, loop.notify= runs when the run ends; a command that fails is reported, nothing more.
s3=$(mkm M15 "Loop notify plain")
echo "loop.notify=cat >/dev/null; echo oops; exit 3" >>.flow/config && git commit -qm "Notify" .flow/config
expect_out "dry run: what loop.notify does" '^  notify: loop\.notify runs when a run ends \(the report on stdin\);$' env PATH="$FC" flow loop M15 --dry-run
out=$(env PATH="$FC" flow loop M15 --max 1 2>&1); rc=$?
expect_out "loop.notify without --watch: run when the run ends; its failure is reported" \
  '^flow loop: the notify command failed \(exit 3; its output: \.ticket-drafts/loop/notify\.log\)\.$' printf '%s\n' "$out"
expect_rc "...the run's exit code is its own" 0 test "$rc" -eq 0
expect_out "...its output kept" '^oops$' cat .ticket-drafts/loop/notify.log
git switch -q main && git reset -q --hard HEAD~1
expect_out "dry run --watch: what the watch does" '^flow loop: watching: up to 5 ticket\(s\) a run in M15;' env PATH="$FC" flow loop M15 --watch --dry-run
expect_out "...it waits at the usage limit too" 'at the usage limit: wait for its reset and resume' env PATH="$FC" flow loop M15 --watch --dry-run
expect_out "...without loop.notify: nobody told" '^  notify: nobody \(loop\.notify=<command>' env PATH="$FC" flow loop M15 --dry-run
flow ticket set "$s3" todo >/dev/null
econn=$(mk8 "Loop econn")
out=$(env PATH="$FC" FAKE_CLAUDE_JSON=1 FAKE_CLAUDE_PLAN="$econn=econn" FLOW_LOOP_RETRY_WAIT=0 flow loop M8 --max 1 2>&1)
expect_not "a session that ended normally, mentioning a network error, is not retried as an API error" 'retrying in' printf '%s\n' "$out"
expect_out "...but asked to save its work" "#$econn: did not finish cleanly" printf '%s\n' "$out"
flow ticket set "$econn" todo >/dev/null
git switch -q main
ratet=$(mk8 "Loop rate text")
out=$(env PATH="$FC" FAKE_CLAUDE_JSON=1 FAKE_CLAUDE_PLAN="$ratet=ratetext" flow loop M8 --max 1 2>&1)
expect_not "a session that ended normally, mentioning a rate limit, did not meet the usage limit" 'usage limit' printf '%s\n' "$out"
expect_out "...it is asked to save its work" "#$ratet: did not finish cleanly" printf '%s\n' "$out"
flow ticket set "$ratet" todo >/dev/null
git switch -q main
hlim=$(mk8 "Loop hang then limit")
out=$(env PATH="$FC" FAKE_CLAUDE_PLAN="$hlim=hang-limit" FLOW_LOOP_TICKET_SECONDS=2 flow loop M8 --max 1 2>&1); rc=$?
expect_out "the usage limit during the rescue stops the loop as a usage limit" "usage limit reached during #$hlim" printf '%s\n' "$out"
expect_out "...recorded as such" '^usage-limit ' last_run "$hlim"
expect_out "...and the ticket is not blocked (the next run resumes it)" "^#$hlim +in-progress " flow ticket list
git add -A . && git commit -qm "WIP by hand" && git switch -q main
flow ticket set "$hlim" todo >/dev/null
setup1=$(mk8 "Loop setup one") && setup2=$(mk8 "Loop setup two") && setup3=$(mk8 "Loop setup three")
out=$(env PATH="$FC" FAKE_CLAUDE_PLAN="$setup1=setup $setup2=setup" flow loop M8 2>&1); rc=$?
expect_out "two tickets blocked by the machine stop the loop" 'two tickets were blocked by this machine, not by the tickets: #[0-9]+: flow verify could not run \(Demo is open\);' printf '%s\n' "$out"
expect_not "...before the next ticket" "#$setup3 Loop setup three: implementing" printf '%s\n' "$out"
for t in "$setup1" "$setup2" "$setup3"; do flow ticket set "$t" todo >/dev/null; done
git switch -q main
purpose1=$(mk8 "Loop purpose one") && purpose2=$(mk8 "Loop purpose two")
out=$(env PATH="$FC" FAKE_CLAUDE_JSON=1 FAKE_CLAUDE_PLAN="$purpose1=blocked $purpose2=blocked" \
  FAKE_DENIALS='[{"tool_name": "Bash", "tool_use_id": "t1", "tool_input": {"command": "git checkout main"}}]' flow loop M8 --max 2 2>&1)
expect_out "commands the loop denies on purpose are named" 'git checkout main \(denied on purpose\)' printf '%s\n' "$out"
expect_not "...but do not count as a machine problem" 'blocked by this machine' printf '%s\n' "$out"
for t in "$purpose1" "$purpose2"; do flow ticket set "$t" todo >/dev/null; done
git switch -q main
denied=$(mk8 "Loop denied")
out=$(env PATH="$FC" FAKE_CLAUDE_JSON=1 FAKE_CLAUDE_PLAN="$denied=denied" \
  FAKE_DENIALS='[{"tool_name": "Bash", "tool_use_id": "t1", "tool_input": {"command": "npm test -- --watch"}}, {"tool_name": "Bash", "tool_use_id": "t2", "tool_input": {"command": "git push --force"}}, {"tool_name": "WebFetch", "tool_use_id": "t3", "tool_input": {"url": "https://example.com"}}, {"tool_name": "Bash", "tool_use_id": "t4", "tool_input": {"command": "flow verify check && flow verify test; echo \"exit=$?\""}}, {"tool_name": "Bash", "tool_use_id": "t5", "tool_input": {"command": "jq -c \"[.fixes[] | select(.path | test(\\\"Props|wall\\\"))]\" data.json"}}, {"tool_name": "Bash", "tool_use_id": "t6", "tool_input": {"command": "flow verify check\nmake lint"}}, {"tool_name": "Bash", "tool_use_id": "t7", "tool_input": {"command": "python3 -I .ticket-drafts/calc.py | sort"}}, {"tool_name": "Bash", "tool_use_id": "t8", "tool_input": {"command": "dotnet test sim-tests | tail -5"}}, {"tool_name": "Bash", "tool_use_id": "t9", "tool_input": {"command": "python -I .ticket-drafts/calc.py | head -3"}}]' \
  flow loop M8 --max 1 2>&1)
expect_out "denied commands are named with the loop.allow= line that would allow them" \
  "#$denied Loop denied: blocked - .*denied: npm test -- --watch \(loop.allow=Bash\(npm test:\*\)\)" printf '%s\n' "$out"
expect_out "...except the ones the loop denies on purpose" 'git push --force \(denied on purpose\)' printf '%s\n' "$out"
expect_out "...other tools by name" 'WebFetch \(loop.allow=WebFetch\)' printf '%s\n' "$out"
expect_out "...and in a chain only the part that is not allowed" 'echo "exit=\$\?" \(loop.allow=Bash\(echo:\*\)\)' printf '%s\n' "$out"
expect_not "...not what is allowed already" 'loop.allow=Bash\(flow verify' printf '%s\n' "$out"
expect_out "...a | inside quotes is part of the command, not a chain" 'jq -c "\[\.fixes\[\] \| select.* data\.json \(loop\.allow=Bash\(jq:\*\)\)' printf '%s\n' "$out"
expect_not "...so no rule for its pieces" 'loop\.allow=Bash\((select|test|wall)' printf '%s\n' "$out"
expect_out "...and commands on separate lines are a chain" 'make lint \(loop\.allow=Bash\(make lint:\*\)\)' printf '%s\n' "$out"
expect_out "...a drafts script is allowed (the x* rule): only the rest of its chain is named" 'sort \(loop\.allow=Bash\(sort:\*\)\)' printf '%s\n' "$out"
expect_not "...not the script" 'loop\.allow=Bash\(python3' printf '%s\n' "$out"
expect_out "...nor, run with python, the script" 'head -3 \(loop\.allow=Bash\(head:\*\)\)' printf '%s\n' "$out"
expect_not "...(python's rule is there)" 'loop\.allow=Bash\(python' printf '%s\n' "$out"
expect_out "...nor a stack's own command (flow-demo: dotnet test)" 'tail -5 \(loop\.allow=Bash\(tail:\*\)\)' printf '%s\n' "$out"
expect_not "...(its rule is there)" 'loop\.allow=Bash\(dotnet' printf '%s\n' "$out"
expect_out "...and the report lists the lines to add" "^- loop.allow=Bash\\(npm test:\\*\\) \\(#$denied: npm test -- --watch\\)$" printf '%s\n' "$out"
expect_out "...recorded in runs.jsonl" "^\['npm test -- --watch', 'git push --force', 'WebFetch', 'echo \"exit=\\\$\\?\"'\] 9$" env T="$denied" python3 -c '
import json, os; d = [r for r in map(json.loads, open(".ticket-drafts/loop/runs.jsonl")) if r["ticket"] == int(os.environ["T"])][-1]["denied"]; print(d[:4], len(d))'
flow ticket set "$denied" todo >/dev/null
git switch -q main
noisy=$(mk8 "Loop denied noise")
python3 - >"$WORK/noisy-denials.json" <<'PYJSON'
import json
cmds = ["python3 - <<'PY'\nimport json\nfor x in range(3):\n    print(x)  # it's done\nPY",
        "for f in a.txt b.txt; do\n  grep -c coin \"$f\"\ndone",
        "if test -n \"$GAME_TEST_DATABASE_URL\"; then printenv GAME_TEST_DATABASE_URL; fi",
        "sort <<EOF\nb\na\nEOF",
        "python3 - <<'PY'\nprint({\"a\": 1})\nPY",
        "n=$(npm ls --depth 0 | wc -l)",
        "# the data\njq . data.json"]
print(json.dumps([{"tool_name": "Bash", "tool_use_id": "t%d" % i, "tool_input": {"command": c}} for i, c in enumerate(cmds)]))
PYJSON
out=$(env PATH="$FC" FAKE_CLAUDE_JSON=1 FAKE_CLAUDE_PLAN="$noisy=denied" FAKE_DENIALS="$(cat "$WORK/noisy-denials.json")" \
  flow loop M8 --max 1 2>&1)
expect_out "a heredoc is its command, not one command per line of its body (#45)" "python3 - <<'PY' \(loop\.allow=Bash\(python3:\*\)\)" printf '%s\n' "$out"
expect_not "...no lines for a body, a delimiter, shell keywords or comments" \
  'loop\.allow=Bash\((import|print|PY|EOF|for|do|done|if|then|fi|b|a|n=|#|sort)[ :]' printf '%s\n' "$out"
# Claude Code refuses these shapes whatever is allowed (checked with Claude Code 2.1.346): no line is suggested.
expect_out "a loop: no allow line helps, so none is suggested" \
  'for f in a\.txt b\.txt; do grep -c coin "\$f" done \(no loop\.allow= line allows a loop: one command per call, or a script in \.ticket-drafts/\)' printf '%s\n' "$out"
expect_not "...not even for its command" 'loop\.allow=Bash\(grep' printf '%s\n' "$out"
expect_out "a heredoc with an unquoted delimiter: the same" 'sort <<EOF \(no loop\.allow= line allows a heredoc with an unquoted delimiter:' printf '%s\n' "$out"
expect_out "a heredoc whose text has a brace with a quote: the same" "python3 - <<'PY' \(no loop\.allow= line allows a heredoc whose text has a brace with a quote:" printf '%s\n' "$out"
expect_out "a condition: its test and its branch, an argument never taken for a subcommand" \
  'loop\.allow=Bash\(test:\*\).*loop\.allow=Bash\(printenv:\*\)' printf '%s\n' "$out"
expect_out "a command substitution: its commands" 'loop\.allow=Bash\(npm ls:\*\).*loop\.allow=Bash\(wc:\*\)' printf '%s\n' "$out"
expect_out "the report: one line per rule" '^6$' \
  bash -c 'printf "%s\n" "$1" | sed -n "/^Denied (add the line/,/^\$/p" | grep -c "^- loop\.allow="' _ "$out"
expect_out "...and says what a line for an interpreter would allow" \
  "^- loop\.allow=Bash\(python3:\*\) \(#$noisy: python3 - <<'PY'; it would allow any Python code, not only this one\)$" printf '%s\n' "$out"
expect_out "...not for other commands (named without the comment above them)" "^- loop\.allow=Bash\(jq:\*\) \(#$noisy: jq \. data\.json\)$" printf '%s\n' "$out"
flow ticket set "$noisy" todo >/dev/null
git switch -q main
shape1=$(mk8 "Loop shape one") && shape2=$(mk8 "Loop shape two")
out=$(env PATH="$FC" FAKE_CLAUDE_JSON=1 FAKE_CLAUDE_PLAN="$shape1=blocked $shape2=blocked" \
  FAKE_DENIALS='[{"tool_name": "Bash", "tool_use_id": "t1", "tool_input": {"command": "for f in a b; do grep -c x \"$f\"; done"}}]' \
  flow loop M8 --max 2 2>&1)
expect_out "a denial no line can fix is named as such" "#$shape1 Loop shape one: blocked - .*no loop\.allow= line allows a loop" printf '%s\n' "$out"
expect_not "...and it is not this machine's setup (no line to add)" 'blocked by this machine' printf '%s\n' "$out"
for t in "$shape1" "$shape2"; do flow ticket set "$t" todo >/dev/null; done
git switch -q main
# The project's test command: fails after the failverify plan; after flakyverify a test fails, and passes when
# rerun alone where the loop asks for that (FLOW_VERIFY_RETRY_FAILED), in a long log (#42).
cat >"$WORK/loop-verify-test.sh" <<'EOF'
[[ ! -e .ticket-drafts/fail-verify ]] || exit 1
[[ -e .ticket-drafts/flaky-verify ]] || exit 0
echo "retry=${FLOW_VERIFY_RETRY_FAILED:-unset}" >>.ticket-drafts/flaky-verify
seq 1 100
echo "FAILED Game.Tests.FightTests.AutoFightNeverHolds(2)"
[[ ${FLOW_VERIFY_RETRY_FAILED:-} == 1 ]] || exit 1
printf 'FLAKY: %s\n' "Game.Tests.FightTests.AutoFightNeverHolds(2)" "Game.Tests.HudTests.HudShowsScrap" "Game.Tests.FightTests.AutoFightNeverHolds(2)"
seq 1 100
EOF
printf 'demo.check=true\ndemo.test=bash %s\n' "$WORK/loop-verify-test.sh" >>.flow/config && git commit -qm "Quick verify" .flow/config
git pull -q --no-rebase --no-edit origin main && git push -q origin main
failv=$(mk8 "Loop fails verify")
out=$(env FLOW_LOOP_VERIFY= PATH="$FC" FAKE_CLAUDE_PLAN="$failv=failverify" flow loop M8 --max 1 2>&1)
expect_out "a ticket the session calls done is not done when the loop's own tests fail" \
  "#$failv Loop fails verify: blocked - not done after all: its tests fail when the loop runs flow verify" printf '%s\n' "$out"
expect_out "...set to blocked" "^#$failv +blocked " flow ticket list
expect_out "...saying why on the ticket" 'Loop: the run said done, but its tests fail' flow ticket show "$failv"
rm -f .ticket-drafts/fail-verify
git switch -q main
flaky=$(mk8 "Loop flaky verify")
out=$(env FLOW_LOOP_VERIFY= PATH="$FC" FAKE_CLAUDE_PLAN="$flaky=flakyverify" flow loop M8 --max 1 2>&1)
expect_out "a test that fails in the loop's flow verify and passes when rerun alone does not block the ticket (#42)" \
  "#$flaky Loop flaky verify: done, story/$flaky-loop-flaky-verify pushed \(flaky tests, passed when rerun: Game\.Tests\.FightTests\.AutoFightNeverHolds\(2\), Game\.Tests\.HudTests\.HudShowsScrap\)" printf '%s\n' "$out"
expect_out "...the loop asks for the rerun in its flow verify test only" '^retry=1$' cat .ticket-drafts/flaky-verify
expect_not "...(once, in the loop's own run)" '^retry=unset$' cat .ticket-drafts/flaky-verify
expect_out "...it is named on the ticket" "Loop: flaky tests in the loop's flow verify \(they failed, then passed when rerun alone\): Game\.Tests\.FightTests\.AutoFightNeverHolds\(2\), Game\.Tests\.HudTests\.HudShowsScrap\." flow ticket show "$flaky"
expect_out "...recorded in runs.jsonl" "^done \['Game\.Tests\.FightTests\.AutoFightNeverHolds\(2\)', 'Game\.Tests\.HudTests\.HudShowsScrap'\]$" env T="$flaky" python3 -c '
import json, os; r = [r for r in map(json.loads, open(".ticket-drafts/loop/runs.jsonl")) if r["ticket"] == int(os.environ["T"])][-1]; print(r["result"], r["flaky"])'
expect_out "...and in the report" "^- #$flaky Loop flaky verify: Game\.Tests\.FightTests\.AutoFightNeverHolds\(2\), Game\.Tests\.HudTests\.HudShowsScrap$" env PATH="$FC" flow loop report
expect_out "...under its heading" "^Flaky tests \(they failed in the loop's flow verify, then passed when rerun alone" env PATH="$FC" flow loop report
rm -f .ticket-drafts/flaky-verify
git switch -q main
flaky2=$(mk8 "Loop not flaky")
out=$(env FLOW_LOOP_VERIFY= PATH="$FC" flow loop M8 --max 1 2>&1)
expect_out "a ticket whose tests just pass" "#$flaky2 Loop not flaky: done" printf '%s\n' "$out"
expect_not "...has no flaky tests" 'flaky tests|^Flaky tests' printf '%s\n' "$out"
expect_out "...none recorded" '^\[\]$' env T="$flaky2" python3 -c '
import json, os; print([r for r in map(json.loads, open(".ticket-drafts/loop/runs.jsonl")) if r["ticket"] == int(os.environ["T"])][-1]["flaky"])'
git switch -q main
untick=$(mk8 "Loop unticked")
out=$(env FLOW_LOOP_VERIFY= PATH="$FC" FAKE_CLAUDE_PLAN="$untick=unticked" flow loop M8 --max 1 2>&1)
expect_out "...nor when an acceptance criterion is not ticked" "#$untick Loop unticked: blocked - not done after all: 1 acceptance criteria are not ticked" printf '%s\n' "$out"
git switch -q main
echo "loop.verify=off" >>.flow/config && git commit -qm "No loop verify" .flow/config
nov=$(mk8 "Loop without verify")
out=$(env FLOW_LOOP_VERIFY= PATH="$FC" FAKE_CLAUDE_PLAN="$nov=failverify" flow loop M8 --max 1 2>&1)
expect_out "loop.verify=off: the session's own tests count" "#$nov Loop without verify: done" printf '%s\n' "$out"
rm -f .ticket-drafts/fail-verify
git switch -q main
grep -v '^loop\.' .flow/config >.flow/config.tmp && mv .flow/config.tmp .flow/config && git commit -qm "Loop verify back" .flow/config
git switch -q main
b1=$(mk8 "Loop budget one") && b2=$(mk8 "Loop budget two")
out=$(env PATH="$FC" FAKE_CLAUDE_JSON=1 flow loop M8 --budget 1 2>&1)
expect_out "--budget: no ticket starts once the run cost that much" '^Stopped: the run cost \$1\.25, the --budget of \$1\.$' printf '%s\n' "$out"
expect_not "...so the second does not run" "#$b2 Loop budget two: implementing" printf '%s\n' "$out"
git switch -q main
flow ticket set "$b2" todo >/dev/null
ask=$(mk8 "Loop asks")
env PATH="$FC" FAKE_CLAUDE_PLAN="$ask=blocked" flow loop M8 --max 1 >/dev/null 2>&1
git switch -q main
expect_not "a blocked ticket with an open question is not resumed" "^next	$ask	" flow ticket loop-next M8 --answered
sleep 1
flow ticket answer "$ask" Q1 "12 coins" >/dev/null
expect_out "once the lead answered all its questions, the loop resumes it" "^next	$ask	Loop asks	resume$" flow ticket loop-next M8 --answered
expect_not "...(only with --answered)" "^next	$ask	" flow ticket loop-next M8
out=$(env PATH="$FC" flow loop M8 --max 1 2>&1)
expect_out "...saying so" "#$ask Loop asks: its questions are answered; resuming it" printf '%s\n' "$out"
expect_out "...and finishing it" "#$ask Loop asks: done" printf '%s\n' "$out"
git switch -q main
echo "loop.resume_answered=off" >>.flow/config && git commit -qm "No resume" .flow/config
expect_not "loop.resume_answered=off: not resumed" 'resumes it' env PATH="$FC" flow loop M8 --dry-run
grep -v '^loop\.' .flow/config >.flow/config.tmp && mv .flow/config.tmp .flow/config && git commit -qm "Resume back" .flow/config
aside=$(mk8 "Loop set aside")
for k in 1 2; do printf '{"ticket": %s, "result": "not-finished", "reason": "x"}\n' "$aside" >>.ticket-drafts/loop/runs.jsonl; done
: >"$WORK/claude-args"
out=$(env PATH="$FC" flow loop M8 --max 1 2>&1)
expect_out "a ticket whose last 2 runs did not finish is set aside without another run" \
  "#$aside Loop set aside: set aside, 2 runs in a row did not finish" printf '%s\n' "$out"
expect_not "...(no session for it)" "^/flow:implement $aside$" cat "$WORK/claude-args"
expect_out "...set to blocked" "^#$aside +blocked " flow ticket list
flow ticket set "$aside" ready >/dev/null
out=$(env PATH="$FC" flow loop M8 --max 1 2>&1)
expect_out "...and once the lead sets it ready again, it runs again" "#$aside Loop set aside: done" printf '%s\n' "$out"
git switch -q main
# A branch the default branch moved past is merged before its session (#34); a conflict costs no session.
cf=$(mk8 "Loop stale branch") && nx=$(mk8 "Loop after the stale one")
flow ticket branch "$cf" >/dev/null && echo "the ticket's way" >stale.txt && git add stale.txt && git commit -qm "Spec for #$cf"
cfsha=$(git rev-parse HEAD)
git switch -q main && echo "the default branch's way" >stale.txt && git add stale.txt && git commit -qm "Another ticket merged" &&
  git push -q origin main
: >"$WORK/claude-args"
out=$(env PATH="$FC" flow loop M8 --max 1 2>&1)
expect_out "a ticket whose branch conflicts with the default branch is blocked, naming the parts (#34)" \
  "^#$cf Loop stale branch: blocked - merging the default branch into story/$cf-loop-stale-branch conflicts: stale\.txt \(1 conflicting part\) \(no session ran; resolve it, then flow ticket set $cf ready\)$" \
  printf '%s\n' "$out"
expect_not "...without a session" "^/flow:implement $cf$" cat "$WORK/claude-args"
expect_out "...set to blocked" "^#$cf +blocked " flow ticket list
expect_out "...saying why on the ticket, with how to resolve it" '^  stale\.txt \(1 conflicting part\)$' \
  python3 -c 'import json, os, sys; i = [i for i in json.load(open(os.environ["FAKE_GH_STATE"]))["issues"] if i["number"] == int(sys.argv[1])][0]
print("\n".join(c["body"] for c in i["comments"] if c["body"].startswith("Loop: not started, because merging the default branch")))' "$cf"
expect_rc "...its branch as it was" 0 test "$(git rev-parse "story/$cf-loop-stale-branch")" = "$cfsha"
expect_out "...and the loop goes on to the next ticket (not counted in --max)" "^#$nx Loop after the stale one: done" printf '%s\n' "$out"
expect_out "...the report lists it as blocked, with what to do" \
  "^- #$cf Loop stale branch: merge conflict with the default branch: stale\.txt \(1 conflicting part\); then flow ticket set $cf ready$" printf '%s\n' "$out"
expect_out "...and runs.jsonl records it" "^blocked 0 merge conflict with the default branch: stale\.txt" last_run "$cf"
git switch -q "story/$cf-loop-stale-branch" && git merge -q main >/dev/null 2>&1; git checkout -q --theirs stale.txt &&
  git add stale.txt && git commit -q --no-edit && git switch -q main
flow ticket set "$cf" ready >/dev/null
out=$(env PATH="$FC" flow loop M8 --max 1 2>&1)
expect_out "...once the lead resolved it and set it ready, it runs" "^#$cf Loop stale branch: done" printf '%s\n' "$out"
git switch -q main
mk5() { local t; t=$(newnum "$1") && N="$t" python3 -c '
import json, os; p = os.environ["FAKE_GH_STATE"]; s = json.load(open(p))
for i in s["issues"]:
    if i["number"] == int(os.environ["N"]): i["milestone"] = {"title": "M5"}
json.dump(s, open(p, "w"))' && flow ticket set "$t" ready >/dev/null && echo "$t"; }
qa=$(mk5 "Loop asks, no result") && qb=$(mk5 "Loop answers it")
out=$(env PATH="$FC" FAKE_CLAUDE_JSON=1 FAKE_CLAUDE_PLAN="$qa=asknoresult $qb=answer-$qa" flow loop M5 --max 3 2>&1)
expect_out "a ticket the loop set blocked after an unfinished run comes back once the lead answers it during the run" \
  "#$qa Loop asks, no result: its questions are answered; resuming it" printf '%s\n' "$out"
expect_not "...instead of stopping the loop as next again" 'is next again after its run' printf '%s\n' "$out"
git add -A . >/dev/null 2>&1; git commit -qm "by hand" >/dev/null 2>&1; git switch -q main
for t in "$qa" "$qb"; do flow ticket set "$t" todo >/dev/null; drop_branches "$t"; done
git switch -q main
# The loop's own verify has the same time limit; stopping the loop stops its session.
printf 'demo.test=sleep 15.%s\n' "$SLEEP_TAG" >>.flow/config && git commit -qm "Slow tests" .flow/config && git push -q origin main
slow=$(mk8 "Loop slow tests")
out=$(env FLOW_LOOP_VERIFY= PATH="$FC" FLOW_LOOP_TICKET_SECONDS=6 flow loop M8 --max 1 2>&1)
expect_out "the loop's own verify is stopped at the time limit too" "#$slow Loop slow tests: blocked - not done after all: the loop's flow verify did not end within" printf '%s\n' "$out"
expect_rc "...leaving no test running" 1 pgrep -f "sleep 15\\.$SLEEP_TAG\$"
git switch -q main  # the project commands come off main (the loop left the ticket's branch checked out)
grep -Ev '^demo\.(check|test)=' .flow/config >.flow/config.tmp && mv .flow/config.tmp .flow/config && git commit -qm "No quick verify" .flow/config
git push -q origin main
git switch -q main
term=$(mk8 "Loop stopped by hand")
env PATH="$FC" FAKE_CLAUDE_PLAN="$term=hang" flow loop M8 --max 1 >"$WORK/term.out" 2>&1 &
lp=$!
for k in 1 2 3 4 5 6 7 8 9 10; do pgrep -f "sleep 37\\.$SLEEP_TAG\$" >/dev/null && break; sleep 1; done
kill -TERM "$lp"; wait "$lp" 2>/dev/null
expect_rc "stopping the loop (TERM, or Ctrl-C) stops its session and what it started" 1 pgrep -f "sleep 3[78]\\.$SLEEP_TAG\$"
expect_out "every session, also a retry or rescue in the same session (--resume), runs subagents in the foreground" '^ok$' \
  awk '/^--resume$/ { r++ } /^---$/ { s++ } /^CLAUDE_CODE_DISABLE_BACKGROUND_TASKS=1$/ { f++ } END { print (r > 0 && s > 0 && s == f) ? "ok" : r " " s " " f }' "$WORK/claude-args"
expect_out "...and ends the run with its report (#40)" \
  "^Stopped: stopped by Ctrl-C or a TERM during #$term: its work is left as it was on story/$term-loop-stopped-by-hand, uncommitted: the next run resumes it" cat "$WORK/term.out"
expect_out "...listing the ticket" "^- #$term Loop stopped by hand: stopped by Ctrl-C or a TERM while implementing; its work is left" cat "$WORK/term.out"
expect_out "...recorded as stopped" '^stopped ' last_run "$term"
expect_out "...its work left as it was" "^\?\? wip-$term\.txt$" git status --porcelain
expect_rc "...and the run's files gone" 1 test -e .ticket-drafts/loop/now.json
out=$(env PATH="$FC" flow loop M8 --max 1 2>&1)
expect_out "the next run resumes the stopped ticket" "#$term Loop stopped by hand: done" printf '%s\n' "$out"
expect_rc "...with the work it had" 0 git cat-file -e "story/$term-loop-stopped-by-hand:wip-$term.txt"
git switch -q main
# flow loop stop: after the current step; flow loop status: where the run is (#40).
expect_rc "flow loop stop with no run going" 1 flow loop stop
expect_in "...says so" 'no run is going in this checkout' flow loop stop
expect_rc "--now goes with stop only" 1 flow loop --now
expect_out "flow loop status with no run going: how the last one ended" '^Last run: .*, M8: stopped: reached --max 1\. Its report: flow loop report\.$' flow loop status
expect_out "...not running" '^flow loop: not running in this checkout\.$' flow loop status
g1=$(mk8 "Loop status one") && g2=$(mk8 "Loop stops after") && g3=$(mk8 "Loop not started")
out=$(env PATH="$FC" FAKE_CLAUDE_PLAN="$g2=status-stop" flow loop M8 --max 3 2>&1); rc=$?
expect_out "flow loop status during a run: the run" "^flow loop: running in this checkout \(pid [0-9]+\) since [0-9]+:[0-9]+, 0 min, M8, up to 3 ticket\(s\); \\\$0\.00 so far" cat "$WORK/status-during"
expect_out "...its ticket and step" "^Now: #$g2 Loop stops after: implementing, 0 min in\.$" cat "$WORK/status-during"
expect_out "...its log and session" "^  log \.ticket-drafts/loop/$g2-[0-9-]+\.log, session [0-9a-f-]+$" cat "$WORK/status-during"
expect_out "...and what it finished" "^This run so far: #$g1 Loop status one: done\.$" cat "$WORK/status-during"
expect_out "flow loop stop asks the run to end after its current step" '^flow loop: stop requested\. The run ends after its current step' cat "$WORK/stop-out"
expect_out "...which status shows" '^Stop requested: the run ends after its current step' cat "$WORK/status-stop"
expect_out "...the step finishes" "#$g2 Loop stops after: done" printf '%s\n' "$out"
expect_not "...and no other starts" "#$g3 Loop not started: implementing" printf '%s\n' "$out"
expect_out "...the report says why it stopped" '^Stopped: stopped by flow loop stop, between tickets\.$' printf '%s\n' "$out"
expect_rc "...a stop asked for, not a failure (exit 0)" 0 test "$rc" -eq 0
expect_rc "...and the stop is gone with the run" 1 test -e .ticket-drafts/loop/stop
git switch -q main
flow ticket set "$g3" todo >/dev/null
now1=$(mk8 "Loop stopped at once") && now2=$(mk8 "Loop after the stop")
printf '{"ticket": %s, "result": "not-finished", "reason": "x"}\n' "$now1" >>.ticket-drafts/loop/runs.jsonl
env PATH="$FC" FAKE_CLAUDE_PLAN="$now1=hang $now2=hang" flow loop M8 --max 2 >"$WORK/now.out" 2>&1 &
lp=$!
# Until the session is under way: its work written and its command running (a slow machine gets there late).
for k in $(seq 1 60); do [[ -f wip-$now1.txt ]] && pgrep -f "sleep 37\\.$SLEEP_TAG\$" >/dev/null && break; sleep 0.5; done
expect_out "flow loop status names the run's process" "^flow loop: running in this checkout \(pid $lp\)" flow loop status
expect_rc "a second run in the same checkout is refused" 1 env PATH="$FC" flow loop M8 --dry-run
expect_in "...saying why" "a run is going in this checkout already \(pid $lp\)" env PATH="$FC" flow loop M8 --dry-run
out=$(flow loop stop --now 2>&1)
wait "$lp" 2>/dev/null
expect_out "flow loop stop --now stops the run at once, saying how it left the ticket" \
  "^flow loop: stopped by flow loop stop --now during #$now1: its work is left as it was on story/$now1-loop-stopped-at-once, uncommitted: the next run resumes it \(do not commit it by hand\)\. Its report: flow loop report\.$" printf '%s\n' "$out"
expect_rc "...with its session and what it started" 1 pgrep -f "sleep 3[78]\\.$SLEEP_TAG\$"
expect_out "...and the report says so" "^Stopped: stopped by flow loop stop --now during #$now1: its work is left as it was on story/$now1-loop-stopped-at-once, uncommitted" cat "$WORK/now.out"
expect_out "...counting it as stopped by hand" '^Loop report \(.*\): 0 done, 1 stopped by hand' cat "$WORK/now.out"
expect_not "...before the next ticket" "#$now2 Loop after the stop: implementing" cat "$WORK/now.out"
expect_out "flow loop status after it" "^Last run: .*: stopped: stopped by flow loop stop --now during #$now1" flow loop status
out=$(env PATH="$FC" flow loop M8 --max 1 2>&1)
expect_out "a stop is not a failed run: the ticket is not set aside, and the next run resumes it" "#$now1 Loop stopped at once: done" printf '%s\n' "$out"
expect_rc "...with its work" 0 git cat-file -e "story/$now1-loop-stopped-at-once:wip-$now1.txt"
git switch -q main
flow ticket set "$now2" todo >/dev/null && flow ticket set "$g3" ready >/dev/null
echo notime >"$WORK/limit-$g3"
env PATH="$FC" FLOW_LOOP_WAIT=120 flow loop M8 --max 1 --wait >"$WORK/wait.out" 2>&1 &
lp=$!
for k in $(seq 1 120); do flow loop status 2>/dev/null | grep -q '^Now: waiting' && break; sleep 0.5; done
expect_out "flow loop status while the run waits for the usage limit" "^Now: waiting for the usage limit's reset until [0-9]+:[0-9]+; then #$g3 runs again\.$" flow loop status
t0=$SECONDS
flow loop stop >/dev/null
wait "$lp" 2>/dev/null
expect_rc "flow loop stop ends that wait at once" 0 test $((SECONDS - t0)) -lt 30
expect_out "...saying so" "^Stopped: stopped by flow loop stop while waiting for the usage limit's reset" cat "$WORK/wait.out"
flow ticket set "$g3" todo >/dev/null && flow ticket set "$now2" ready >/dev/null
env PATH="$FC" FAKE_CLAUDE_PLAN="$now2=hangclean" flow loop M8 --max 1 >/dev/null 2>&1 &
lp=$!
for k in $(seq 1 60); do pgrep -f "sleep 37\\.$SLEEP_TAG\$" >/dev/null && break; sleep 0.5; done  # its session under way
out=$(flow loop stop --now 2>&1)
wait "$lp" 2>/dev/null
expect_out "flow loop stop --now with nothing uncommitted says where the work is" \
  "^flow loop: stopped by flow loop stop --now during #$now2: its work so far is on story/$now2-loop-after-the-stop: the next run resumes it\\. " printf '%s\n' "$out"
git switch -q main
flow ticket set "$now2" todo >/dev/null
sleep 0 & dead=$!; wait "$dead"
printf '{"pid": %s, "run": "2026-01-01T00:00:00Z", "state": "step", "ticket": 7, "doing": "implementing"}' "$dead" >.ticket-drafts/loop/now.json
printf '{"run": "2026-01-01T00:00:00Z", "milestone": "M8", "max": 1, "stopped": null}' >.ticket-drafts/loop/last-run.json
expect_out "a run that was killed: status says it ended without its report" \
  '^Last run: 2026-01-01 00:00 UTC, M8: ended during #7 \(implementing\) without its report' flow loop status
expect_rc "...and it does not hold up the next run" 0 env PATH="$FC" flow loop M8 --dry-run
rm -f .ticket-drafts/loop/now.json
git switch -q main
# What a spec needs on the machine ("### Prerequisites") is checked before a session starts (#45).
PREREQS="$FLOW/scripts/prereqs.py"
prereqs_of() { printf '%s\n' "$1" | env SET_VAR=x EMPTY_VAR= python3 -I "$PREREQS" "${@:2}"; }
port=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')  # free: nothing answers
prq="## Spec
### Prerequisites
- env: SET_VAR (is set)
- env: EMPTY_VAR, MISSING_VAR, needed by the tests
- \`cmd: sh\`
* **cmd:** no-such-program-x (compose v2)
- service: the test db (127.0.0.1:$port)
- service: a queue, wherever it runs
- a machine with a lot of memory
### Open questions
- env: NOT_A_PREREQUISITE"
expect_out "prereqs: an unset or empty variable is missing" '^env	EMPTY_VAR is not set$' prereqs_of "$prq"
expect_out "...each of several on a line" '^env	MISSING_VAR is not set$' prereqs_of "$prq"
expect_out "...a program not on PATH" '^cmd	no-such-program-x is not on PATH$' prereqs_of "$prq"
expect_out "...and a service that does not answer" "^service	the test db does not answer at 127\.0\.0\.1:$port$" prereqs_of "$prq"
expect_out "...nothing else: what is there, what cannot be checked, and other parts of the spec" '^4$' bash -c 'printf "%s\n" "$1" | grep -c .' _ "$(prereqs_of "$prq")"
expect_rc "...and no item, none or a code block: nothing missing" 0 test -z "$(prereqs_of '### Prerequisites
none
```
- env: IN_A_CODE_BLOCK
```')"
cat >"$WORK/listen.py" <<'PY'
import socket, sys, time
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
time.sleep(float(sys.argv[2])); s.bind(("127.0.0.1", int(sys.argv[1]))); s.listen(20); s.settimeout(60)
end = time.time() + 60
while time.time() < end:
    try: s.accept()[0].close()
    except OSError: break
PY
python3 "$WORK/listen.py" "$port" 2 & listener=$!
expect_not "--wait: a service that is still starting gets time to answer" 'does not answer' prereqs_of "$prq" --wait 30
kill "$listener" 2>/dev/null; wait "$listener" 2>/dev/null
needs_body() { printf 'Spec.\n\n### Prerequisites\n%s\n\n### Open questions\nnone\n' "$2" | flow ticket section "$1" Spec >/dev/null; }
rm -rf .ticket-drafts/loop
p1=$(mkm M16 "Loop needs a database") && p2=$(mkm M16 "Loop needs nothing")
needs_body "$p1" "- env: LOOP_TEST_DB (the test database)
- cmd: no-such-program-x
- service: postgres (127.0.0.1:$port)"
lacks="LOOP_TEST_DB is not set, no-such-program-x is not on PATH, postgres does not answer at 127\.0\.0\.1:$port"
expect_out "dry run: names the tickets whose prerequisites are missing here" '^Needs setup \(missing on this machine now' env PATH="$FC" flow loop M16 --dry-run
expect_out "...with what" "^  #$p1 Loop needs a database: $lacks$" env PATH="$FC" flow loop M16 --dry-run
: >"$WORK/claude-args"
out=$(env PATH="$FC" flow loop M16 --max 1 2>&1); rc=$?
expect_out "a run says so as it starts" "^  #$p1 Loop needs a database: $lacks$" printf '%s\n' "$out"
expect_out "a ticket whose prerequisites are missing is skipped" "^#$p1 Loop needs a database: skipped, needs setup: $lacks \(no session ran to implement it; the next run takes it\)$" printf '%s\n' "$out"
expect_not "...without a session" "^/flow:implement $p1$" cat "$WORK/claude-args"
expect_out "...not counted against --max: the loop goes on" "^#$p2 Loop needs nothing: done" printf '%s\n' "$out"
expect_out "...still ready" "^#$p1 +ready " flow ticket list
expect_out "...counted in the report" '^Loop report \(.*\): 1 done, 1 skipped \(needs setup\); 0 min\.$' printf '%s\n' "$out"
expect_out "...and listed there with what it needs" "^- #$p1 Loop needs a database: $lacks$" printf '%s\n' "$out"
expect_out "...recorded" '^needs-setup 0 LOOP_TEST_DB is not set' last_run "$p1"
expect_out "flow ticket loop-next --skip leaves tickets out" '^none$' flow ticket loop-next M16 --skip "$p1,$p2"
git switch -q main
# The loop sets things up itself: loop.env_file= (variables) and loop.setup= (a command before each ticket).
needs_body "$p1" "- env: LOOP_TEST_DB (the test database)
- service: postgres (127.0.0.1:$port)"
printf '# comment\nexport LOOP_TEST_DB="postgres://x y"\nLOOP_TEST_OWN=file\nANTHROPIC_API_KEY=never\nUID=5\n' >.env.loop
cat >"$WORK/setup.sh" <<SETUP
echo run >>"$WORK/setup-runs"
nohup python3 "$WORK/listen.py" $port 1 >/dev/null 2>&1 &
echo \$! >>"$WORK/setup-pids"
SETUP
printf 'loop.env_file=.env.loop\nloop.setup=bash "$WORK/setup.sh"\n' >>.flow/config && git commit -qm "The loop sets up" .flow/config
expect_in "loop.env_file: a file git would commit is refused" 'loop\.env_file=\.env\.loop is not gitignored' env PATH="$FC" flow loop M16 --dry-run
echo ".env.loop" >>.git/info/exclude
expect_out "dry run: the variables' file, not their values" 'variables for the sessions: 4 from \.env\.loop \(loop\.env_file=\);' env PATH="$FC" flow loop M16 --dry-run
expect_not "...a variable in it is not missing" 'LOOP_TEST_DB is not set|postgres://' env PATH="$FC" flow loop M16 --dry-run
expect_out "...and a service loop.setup may start is said to be one" 'loop\.setup= runs before each ticket: it may start the services' env PATH="$FC" flow loop M16 --dry-run
expect_rc "...without running it" 1 test -e "$WORK/setup-runs"
: >"$WORK/claude-args"
out=$(env -u ANTHROPIC_API_KEY PATH="$FC" LOOP_TEST_OWN=mine flow loop M16 --max 1 2>&1)
expect_out "loop.setup starts the service and the ticket runs" "^#$p1 Loop needs a database: done" printf '%s\n' "$out"
expect_out "...run once for the ticket" '^1$' grep -c run "$WORK/setup-runs"
expect_out "its session has the file's variables; the environment's own win, and an API key never passes" \
  '^LOOP_TEST_DB=postgres://x y LOOP_TEST_OWN=mine ANTHROPIC_API_KEY=unset$' cat "$WORK/claude-args"
while read -r k; do kill "$k" 2>/dev/null; done <"$WORK/setup-pids"
git switch -q main
sed 's/^loop\.setup=.*/loop.setup=echo nope; exit 4/' .flow/config >.flow/config.tmp && mv .flow/config.tmp .flow/config && git commit -qm "A setup that fails" .flow/config
p3=$(mkm M16 "Loop setup fails")
needs_body "$p3" "- service: postgres (127.0.0.1:$port)"
out=$(env PATH="$FC" FLOW_LOOP_SERVICE_WAIT=0 flow loop M16 2>&1); rc=$?
expect_out "a loop.setup that fails is named with what is missing" \
  "^#$p3 Loop setup fails: skipped, needs setup: postgres does not answer at 127\.0\.0\.1:$port - loop\.setup failed: exit 4, its output in \.ticket-drafts/loop/setup\.log " printf '%s\n' "$out"
expect_out "...and the run ends naming the ticket" "^Stopped: nothing left to implement in M16 \(but #$p3: needs setup on this machine\)\.$" printf '%s\n' "$out"
needs_body "$p3" "none"
out=$(env PATH="$FC" flow loop M16 2>&1)
expect_out "...but alone it keeps no ticket from running" "^#$p3 Loop setup fails: done" printf '%s\n' "$out"
git switch -q main
grep -v '^loop\.setup=' .flow/config >.flow/config.tmp && mv .flow/config.tmp .flow/config && git commit -qm "No setup command" .flow/config
# A stopped run's uncommitted work: the loop cannot go on to another ticket in this checkout.
p4=$(mkm M16 "Loop resumes, needs setup") && p5=$(mkm M16 "Loop after the resumed one")
needs_body "$p4" "- cmd: no-such-program-x"
flow ticket claim "$p4" >/dev/null && flow ticket branch "$p4" >/dev/null && echo half >"wip-$p4.txt"
out=$(env PATH="$FC" flow loop M16 2>&1); rc=$?
expect_out "an unfinished ticket with uncommitted work that needs setup stops the loop" \
  "^Stopped: #$p4 has uncommitted work of an earlier run in this checkout and needs setup: no-such-program-x is not on PATH; set it up" printf '%s\n' "$out"
expect_rc "...with exit 1" 0 test "$rc" -eq 1
expect_rc "...the work left there" 0 test -f "wip-$p4.txt"
expect_not "...and no other ticket started" "#$p5 " sh -c 'printf "%s\n" "$1" | sed "/^Next run/d; /^  #/d"' _ "$out"
rm -f "wip-$p4.txt"; git switch -q main
flow ticket set "$p4" todo >/dev/null && flow ticket set "$p5" todo >/dev/null
# --watch: a skipped ticket runs once what it needs is there, without starting runs meanwhile.
p6=$(mkm M17 "Loop watch setup")
needs_body "$p6" "- env: LOOP_TEST_LATER"
env PATH="$FC" FLOW_LOOP_WATCH_SECONDS=1 FLOW_LOOP_WATCH_IDLE=60 flow loop M17 --watch >"$WORK/watch.out" 2>&1 &
lp=$!
until_watching
sleep 3  # a few checks
expect_out "--watch: what a skipped ticket waits for" "^Now: waiting for setup on this machine for #$p6 \(LOOP_TEST_LATER is not set\)\.$" flow loop status
expect_not "...no run starts for it meanwhile" 'run 2 of the watch starts' cat "$WORK/watch.out"
echo "LOOP_TEST_LATER=1" >>.env.loop
wait "$lp"
expect_out "...once it is there, the next run takes it" "^flow loop: #$p6 Loop watch setup can go on: run 2 of the watch starts\.$" cat "$WORK/watch.out"
expect_out "...and implements it" "^#$p6 Loop watch setup: done" cat "$WORK/watch.out"
git switch -q main
grep -v '^loop\.' .flow/config >.flow/config.tmp && mv .flow/config.tmp .flow/config && git commit -qm "No loop settings" .flow/config
rm -f .env.loop
# --only: a run takes the listed tickets and nothing else.
o1=$(newnum "Only one") && o2=$(newnum "Only two") && o3=$(newnum "Only after one" "$o1") && o4=$(newnum "Only done")
for n in "$o1" "$o2" "$o3"; do flow ticket set "$n" ready >/dev/null; done
gh issue close "$o4" >/dev/null
NUMS="$o1 $o2 $o3 $o4" python3 -c '
import json, os; p = os.environ["FAKE_GH_STATE"]; s = json.load(open(p)); ns = set(map(int, os.environ["NUMS"].split()))
for i in s["issues"]:
    if i["number"] in ns: i["milestone"] = {"title": "M7"}
json.dump(s, open(p, "w"))'
expect_out "loop-next --only: only the listed ticket" "^next	$o2	Only two	implement$" flow ticket loop-next --only "$o2"
expect_out "...nothing else, not even a then" '^1$' bash -c 'flow ticket loop-next --only "$1" | wc -l | tr -d " "' _ "$o2"
expect_out "...several, in the usual order" "^next	$o1	Only one	implement\$|then	$o2	Only two	implement$" \
  bash -c 'flow ticket loop-next --only "$1,$2" | paste -sd "|" -' _ "$o2" "$o1"
expect_out "...a listed one whose dependency is not merged waits for it" "^waits	$o3	Only after one	#$o1 \(ready\)$" flow ticket loop-next --only "$o3"
expect_out "...with a milestone, only those of them in it" '^none$' flow ticket loop-next M9 --only "$o2"
expect_in "flow loop --only takes ticket numbers only" 'flow loop: --only takes ticket numbers, e\.g\. --only 112,115' env PATH="$FC" flow loop --only abc --dry-run
out=$(env PATH="$FC" flow loop --only "#$o2, $o3 $o4 9999" --dry-run 2>&1)
expect_out "dry run: the listed tickets, written as the lead likes (#, commas, spaces)" "^flow loop: up to [0-9]+ ticket\(s\) among #$o2, #$o3, #$o4, #9999;" printf '%s\n' "$out"
expect_out "...the first it takes" "^First: #$o2 Only two" printf '%s\n' "$out"
expect_out "...one waiting for a merge" "#$o3 Only after one: needs #$o1 \(ready\) merged" printf '%s\n' "$out"
expect_out "...and why the others are not taken: done" "^- #$o4: done$" printf '%s\n' "$out"
expect_out "...no such ticket" '^- #9999: no such ticket$' printf '%s\n' "$out"
expect_out "...outside the milestone given" "^- #$o2: not in M9$" env PATH="$FC" flow loop M9 --only "$o2" --dry-run
out=$(env PATH="$FC" flow loop --only "$o2" --max 3 2>&1)
expect_out "a run with --only implements the listed ticket" "^#$o2 Only two: done, story/$o2-only-two pushed" printf '%s\n' "$out"
expect_out "...and stops there, not taking another" "^Stopped: nothing left to implement among #$o2\.$" printf '%s\n' "$out"
expect_out "...the others stay as they were" "^#$o1 +ready " flow ticket list
expect_out "...the report names the list" "^Loop report \([0-9-]+ [0-9:]+ UTC, only #$o2\): 1 done;" printf '%s\n' "$out"
expect_out "...so does flow loop report, and its next run is of the list too" "^Next run: nothing to take now" env PATH="$FC" flow loop report
expect_out "flow loop status: the last run's list" "^Last run: [0-9-]+ [0-9:]+ UTC, only #$o2" env PATH="$FC" flow loop status
git switch -q main
# Every ticket of this group (their numbers come again once the gh state is restored).
for n in $(seq "$first" "$(python3 -c 'import json, os; print(max(i["number"] for i in json.load(open(os.environ["FAKE_GH_STATE"]))["issues"]))')"); do drop_branches "$n"; done
git switch -q main
expect_not "the loop tests leave main's .flow/config as they found it" '^(demo\.(check|test)|loop\.)' cat .flow/config
expect_not "...also on origin (ticket branches start there)" '^(demo\.(check|test)|loop\.)' git show origin/main:.flow/config
rm -rf .ticket-drafts/loop "$WORK/claude-args"
cp "$WORK/gh-before-loop.json" "$FAKE_GH_STATE"

# --------------------------------------------------------------------------------------------------
group "Without the lead's spec review (spec.approval=auto)"
cp "$FAKE_GH_STATE" "$WORK/gh-before-auto.json"
git switch -q main
m8() { NUMS="$*" python3 -c '
import json, os; p = os.environ["FAKE_GH_STATE"]; s = json.load(open(p)); ns = set(map(int, os.environ["NUMS"].split()))
for i in s["issues"]:
    if i["number"] in ns: i["milestone"] = {"title": "M8"}
json.dump(s, open(p, "w"))'; }
spec_body() { printf 'Spec.\n\n### Open questions\n%s\n' "$2" >".ticket-drafts/$1-spec.md"; flow ticket section "$1" Spec --file ".ticket-drafts/$1-spec.md" >/dev/null; }
sw=$(newnum "Spec written earlier") && sa=$(newnum "Spec by the loop") && sq=$(newnum "Spec with questions")
sd=$(newnum "Spec after the loop's" "$sa") && sx=$(newnum "Spec waiting for answers")
m8 "$sw" "$sa" "$sq" "$sd" "$sx"
flow ticket set "$sw" spec >/dev/null && spec_body "$sw" none
flow ticket set "$sx" spec >/dev/null && spec_body "$sx" "1. Which rarity colors?"
expect_out "the lead's mode: the loop takes no todo ticket and no unapproved spec" '^none$' flow ticket loop-next M8
expect_out "FLOW_SPEC_APPROVAL (flow loop's mode for its whole run) wins over the checked-out .flow/config" \
  "^next	$sw	Spec written earlier	approve$" env FLOW_SPEC_APPROVAL=auto flow ticket loop-next M8
expect_rc "spec-done refuses a ticket that is not in spec" 1 flow ticket spec-done "$sa"
flow ticket set "$sa" spec >/dev/null
expect_in "...and one whose spec is not written yet (only the placeholder)" 'no written spec' flow ticket spec-done "$sa"
flow ticket set "$sa" todo >/dev/null
echo "spec.approval=yes" >>.flow/config
expect_out "an unknown spec.approval value keeps the lead's review" 'The lead reviews it' flow ticket spec-done "$sw"
expect_in "...and doctor flags it" 'FAIL  spec.approval=yes in \.flow/config' flow doctor --quick
grep -v '^spec\.approval=' .flow/config >.flow/config.tmp && mv .flow/config.tmp .flow/config
# Pushed, as the lead does: ticket branches start from origin's default branch.
echo "spec.approval=auto" >>.flow/config && git commit -qm "Specs without the lead's review" .flow/config && git pull -q --no-rebase --no-edit origin main && git push -q origin main
expect_in "doctor shows the mode" 'spec approval: automatic \(spec\.approval=auto\)' flow doctor --quick
expect_out "loop-next: a written spec without open questions, approved and implemented" "^next	$sw	Spec written earlier	approve$" flow ticket loop-next M8
expect_out "...a todo ticket, specced first" "^then	$sa	Spec by the loop	spec$" flow ticket loop-next M8
expect_not "...never a spec with open questions" "	$sx	" flow ticket loop-next M8
expect_out "...and a todo ticket whose dependency is not merged waits" "^waits	$sd	Spec after the loop's	#$sa \(todo\)$" flow ticket loop-next M8
expect_out "dry run: the loop writes the specs" 'specs: written by the loop for todo tickets and approved automatically' env PATH="$FC" flow loop M8 --dry-run
expect_out "...and says how each ticket starts" "First: #$sw Spec written earlier \(its written spec is approved automatically first\)" env PATH="$FC" flow loop M8 --dry-run
expect_out "...for the next ones too" "Then, as things stand: #$sa Spec by the loop \(writes its spec first\)" env PATH="$FC" flow loop M8 --dry-run
: >"$WORK/claude-args"
out=$(env PATH="$FC" FAKE_CLAUDE_SPEC="$sq=questions" flow loop M8 --max 3 2>&1)
expect_out "a spec written earlier: approved, then implemented" "#$sw Spec written earlier: spec \(written earlier\) approved automatically$" printf '%s\n' "$out"
expect_out "...and done" "#$sw Spec written earlier: done, story/$sw-" printf '%s\n' "$out"
expect_out "a todo ticket: its spec written and approved in one session" "#$sa Spec by the loop: spec written, approved automatically \(no open questions\); 0 min$" printf '%s\n' "$out"
expect_out "...then implemented in the next" "#$sa Spec by the loop: done, story/$sa-spec-by-the-loop pushed" printf '%s\n' "$out"
expect_out "...on the branch that has its spec commit" '^Spec for ticket '"$sa"' ' git log --format=%s "story/$sa-spec-by-the-loop"
expect_out "a spec with open questions waits for the lead, and the loop goes on" "#$sq Spec with questions: its spec has 1 open question\(s\) for the lead; 0 min$" printf '%s\n' "$out"
expect_out "...counted against --max" '^Loop report \(.*\): 2 done, 1 with spec questions; 0 min\.$' printf '%s\n' "$out"
expect_out "...and the report lists the spec's questions, whole (#45)" "^- #$sq Spec with questions: 1\. How many coins\? Recommended: 50, as ECONOMY\.md's chests\.$" printf '%s\n' "$out"
expect_out "the architect is told what else the run allows (#45)" \
  'and these the stack or the project allows: Bash\(dotnet build:\*\) Bash\(dotnet test:\*\)[^,]*, each command on its own' \
  bash -c 'tr "\n" " " <"$1" | tr -s " "' _ "$WORK/claude-args"
expect_out "...and that a denied command is setup, never a rule in the spec" \
  'A denied command is this machine.s setup: it never goes into the spec as a rule' bash -c 'tr "\n" " " <"$1" | tr -s " "' _ "$WORK/claude-args"
expect_out "...and what follows the answers" "^Then the next run applies your answers to $sq \(or /flow:spec N\): once no question is left the spec is approved automatically\.$" printf '%s\n' "$out"
expect_out "...and the specs nobody reviewed" "^Specs nobody reviewed \(approved automatically\): #$sw, #$sa$" printf '%s\n' "$out"
expect_not "...not a spec waiting for answers from before the run" "#$sx " sh -c 'printf "%s\n" "$1" | sed -n "/^Loop report/,\$p"' _ "$out"
expect_out "...left in spec" "^#$sq +spec " flow ticket list
expect_out "the approvals are noted on the issues as not reviewed" 'Spec approved automatically \(spec\.approval=auto in \.flow/config\): the lead has not reviewed it' flow ticket show "$sa"
expect_out "...through spec -> ready, which flow ticket context reads as the approval" '^status: spec -> ready$' flow ticket show "$sw" --all
expect_out "the spec session runs /flow:spec N" "^/flow:spec $sa$" cat "$WORK/claude-args"
expect_out "...with the unattended spec rules" "Follow /flow:spec for ticket #$sa" cat "$WORK/claude-args"
expect_out "...never answering the spec's questions" "never answer the spec's open questions yourself" cat "$WORK/claude-args"
expect_out "...and without --answer, a spec written earlier whose questions have no answer waits: no architect" \
  "With none answered, do not start the architect: run flow ticket spec-done $sa and end" cat "$WORK/claude-args"
expect_not "no spec session for a spec written earlier" "^/flow:spec $sw$" cat "$WORK/claude-args"
expect_out "the sessions get the run's mode" '^FLOW_SPEC_APPROVAL=auto$' cat "$WORK/claude-args"
expect_not "...every one of them" '^FLOW_SPEC_APPROVAL=(lead|unset)$' cat "$WORK/claude-args"
expect_rc "runs.jsonl: the spec and the implement step of each ticket" 0 env SA="$sa" SQ="$sq" SW="$sw" python3 -c '
import json, os
recs = [json.loads(l) for l in open(".ticket-drafts/loop/runs.jsonl")]
by = lambda t: [(r["step"], r["result"]) for r in recs if r["ticket"] == int(os.environ[t])]
assert by("SW") == [("implement", "done")], by("SW")
assert by("SA") == [("spec", "specced"), ("implement", "done")], by("SA")
assert by("SQ") == [("spec", "questions")], by("SQ")'
expect_rc "...and the spec logs are apart from the implement logs" 0 test -n "$(ls .ticket-drafts/loop/"$sa"-spec-*.log)"
git switch -q main
sl=$(newnum "Spec limited") && sb=$(newnum "Spec blocked") && ss=$(newnum "Spec done by the session")
m8 "$sl" "$sb" "$ss"
touch "$WORK/limit-$sl"
expect_rc "the usage limit stops a spec session too" 1 env PATH="$FC" flow loop M8 --max 1
expect_out "...leaving its work on the ticket's branch" "^\?\? wip-spec-$sl\.txt$" git status --porcelain
: >"$WORK/claude-args"
out=$(env PATH="$FC" FAKE_CLAUDE_SPEC="$sb=blocked $ss=self" flow loop M8 --max 3 --answer 2>&1)
expect_out "--answer in a spec run: the spec's questions researched together" "one flow:researcher subagent .* for every 5 questions" \
  bash -c 'tr "\n" " " <"$1"' _ "$WORK/claude-args"
expect_out "...then the same architect continued with the answers, keeping its context" \
  'continue the same architect \(SendMessage to its agent id; load the tool with ToolSearch first' bash -c 'tr "\n" " " <"$1"' _ "$WORK/claude-args"
expect_out "...a fresh one in apply mode only when it cannot be continued" "start a fresh one with a prompt that starts \"Apply mode for #$sb\"" \
  bash -c 'tr "\n" " " <"$1"' _ "$WORK/claude-args"
expect_out "...never building on a value before its answer" 'never build on a value before its answer' cat "$WORK/claude-args"
expect_out "...and a spec written by an earlier run is never written again: its answers go to apply mode" \
  'If the spec is written already .*never write it again\. .*go to the architect in apply mode: a prompt that starts "Apply mode for #' \
  bash -c 'tr "\n" " " <"$1"' _ "$WORK/claude-args"
expect_out "...after researching its questions that have no answer yet" 'Research the ones without an answer first' cat "$WORK/claude-args"
expect_out "...told which commands work unattended" 'no pipes or chains: grep \| sort is denied' cat "$WORK/claude-args"
expect_out "rerun: it resumes the spec despite the uncommitted work" "#$sl Spec limited: spec written, approved automatically" printf '%s\n' "$out"
expect_out "...and implements it" "#$sl Spec limited: done" printf '%s\n' "$out"
expect_rc "...with that work committed" 0 git cat-file -e "story/$sl-spec-limited:wip-spec-$sl.txt"
expect_out "a spec session that ends blocked: the loop goes on" "#$sb Spec blocked: blocked while writing its spec - the push failed; 0 min$" printf '%s\n' "$out"
expect_out "...and the report says how to send it back" "^- #$sb Spec blocked: the push failed \(while writing its spec: flow ticket set $sb todo\)$" printf '%s\n' "$out"
expect_out "a session that ran spec-done itself: approved once, then implemented" "#$ss Spec done by the session: spec written, approved automatically" printf '%s\n' "$out"
expect_out "...done" "#$ss Spec done by the session: done" printf '%s\n' "$out"
expect_out "...with one approval note" '^1$' sh -c "flow ticket show $ss | grep -c 'Spec approved automatically'"
git switch -q main
expect_out "spec-done in the auto mode: no repo admin needed" "#$sx: the spec has 1 open question" env FAKE_GH_PERMISSION=WRITE flow ticket spec-done "$sx"
spec_body "$sx" none
expect_out "...and once the questions are gone the spec is approved" "#$sx: spec -> ready" env FAKE_GH_PERMISSION=WRITE flow ticket spec-done "$sx"
mk6() { local t; t=$(newnum "$1") && N="$t" python3 -c '
import json, os; p = os.environ["FAKE_GH_STATE"]; s = json.load(open(p))
for i in s["issues"]:
    if i["number"] == int(os.environ["N"]): i["milestone"] = {"title": "M6"}
json.dump(s, open(p, "w"))' && echo "$t"; }
sf=$(mk6 "Spec session fails")
out=$(env PATH="$FC" FAKE_CLAUDE_JSON=1 FAKE_CLAUDE_SPEC="$sf=fail" flow loop M6 --max 1 2>&1)
expect_out "a spec session that failed before it started is recorded as not started" '^not-started ' last_run "$sf"
expect_out "...and leaves the ticket todo" "^#$sf +todo " flow ticket list
flow ticket set "$sf" blocked >/dev/null  # out of the way
sk=$(mk6 "Spec architect killed")
out=$(env PATH="$FC" FAKE_CLAUDE_JSON=1 FAKE_CLAUDE_SPEC="$sk=background" \
  FAKE_SUBAGENTS='{"requested": {"unset": 1}, "started_in_background": 1, "completed": 0, "killed": {"system": 1}}' flow loop M6 --max 1 2>&1)
expect_out "a session that ended while its subagent still ran says so" \
  "#$sk Spec architect killed: not finished \(.*; a subagent was killed: the session ended before it finished \(exit 0\)\)" printf '%s\n' "$out"
expect_not "...instead of the generic reason" 'without a result' printf '%s\n' "$out"
git switch -q main
flow ticket set "$sk" blocked >/dev/null  # out of the way
sz=$(mk6 "Spec set aside")
for k in 1 2; do printf '{"ticket": %s, "result": "not-finished", "reason": "x", "step": "spec"}\n' "$sz" >>.ticket-drafts/loop/runs.jsonl; done
out=$(env PATH="$FC" flow loop M6 --max 1 2>&1)
expect_out "a ticket set aside before its spec was written" "#$sz Spec set aside: set aside, 2 runs in a row did not finish" printf '%s\n' "$out"
expect_out "...is sent back to todo, not ready (its spec is not written)" 'Fix it by hand, or set it todo to try again' flow ticket show "$sz"
expect_out "...and the report says so" "^- #$sz Spec set aside: .*\(while writing its spec: flow ticket set $sz todo\)$" printf '%s\n' "$out"
git switch -q main
# A todo ticket whose branch (an earlier spec attempt's) conflicts with the default branch: no spec session (#34).
sc=$(mk6 "Spec stale branch")
flow ticket branch "$sc" >/dev/null && echo "spec side" >spec-stale.txt && git add spec-stale.txt && git commit -qm "Draft for #$sc"
git switch -q main && echo "main side" >spec-stale.txt && git add spec-stale.txt && git commit -qm "Another ticket merged" &&
  git push -q origin main
: >"$WORK/claude-args"
out=$(env PATH="$FC" flow loop M6 --max 1 2>&1)
expect_out "a todo ticket whose branch conflicts is blocked before its spec session" \
  "^#$sc Spec stale branch: blocked - merging the default branch into story/$sc-spec-stale-branch conflicts: spec-stale\.txt \(1 conflicting part\) \(no session ran; resolve it, then flow ticket set $sc todo\)$" \
  printf '%s\n' "$out"
expect_not "...(no session)" "^/flow:spec $sc$" cat "$WORK/claude-args"
expect_out "...the report says to set it todo again, once" "^- #$sc Spec stale branch: merge conflict with the default branch: spec-stale\.txt \(1 conflicting part\); then flow ticket set $sc todo$" \
  printf '%s\n' "$out"
git switch -q main
# A spec that finds the ticket builds on an unmerged ticket records it (flow ticket depends); the loop waits (#49).
sp=$(mk6 "Spec finds a dependency") && sdep=$(newnum "Not merged yet")
flow ticket set "$sdep" review >/dev/null
: >"$WORK/claude-args"
out=$(env PATH="$FC" FAKE_CLAUDE_SPEC="$sp=depends-$sdep" flow loop M6 --max 2 2>&1)
expect_out "a spec that records a dependency it found is approved, but not implemented before that merge (#49)" \
  "^#$sp Spec finds a dependency: spec written, approved automatically; it waits for #$sdep \(review\), which its spec builds on: implemented once merged; 0 min$" \
  printf '%s\n' "$out"
expect_not "...(no implement session)" "^/flow:implement $sp$" cat "$WORK/claude-args"
expect_out "...the report says what it waits for" "waiting for merges: #$sp \(needs #$sdep \(review\)\)" printf '%s\n' "$out"
expect_out "...its Depends on: line has it" "^Depends on: #$sdep$" gh issue view "$sp" --json body --jq .body
gh issue close "$sdep" >/dev/null
git switch -q main
out=$(env PATH="$FC" flow loop M6 --max 1 2>&1)
expect_out "...once that is merged, the next run implements it" "^#$sp Spec finds a dependency: done" printf '%s\n' "$out"
git switch -q main
# A spec whose questions the lead answered after it was saved is taken again: the architect applies them (#40).
mk4() { local t; t=$(newnum "$1") && N="$t" python3 -c '
import json, os; p = os.environ["FAKE_GH_STATE"]; s = json.load(open(p))
for i in s["issues"]:
    if i["number"] == int(os.environ["N"]): i["milestone"] = {"title": "M4"}
json.dump(s, open(p, "w"))' && echo "$t"; }
ap=$(mk4 "Spec answered") && an=$(mk4 "Spec answered before its save") && ns=$(mk4 "Spec answered, nothing saved")
flow ticket set "$ap" spec >/dev/null && spec_body "$ap" "1. Which rarity colors?"
flow ticket set "$an" spec >/dev/null && flow ticket answer "$an" spec "1) gold" >/dev/null && spec_body "$an" "2. Which sound?"
flow ticket set "$ns" spec >/dev/null && spec_body "$ns" "1. How loud?"
expect_out "a spec with open questions and no answers waits for the lead" '^none$' flow ticket loop-next M4
expect_rc "an answer to Q7 on a ticket without one is refused" 1 flow ticket answer "$an" Q7 "chime"
expect_in "...pointing to the spec's numbered questions when it has some" "flow ticket answer $an spec \"7\) \.\.\.\"" flow ticket answer "$an" Q7 "chime"
expect_not "...not on a ticket whose spec has none" 'Its spec has' flow ticket answer "$sw" Q7 "chime"
sleep 1  # the answers come after the save, in GitHub's time (seconds)
expect_out "flow ticket answer spec: the next loop run applies the answers" 'The next flow loop run has the architect apply them' \
  flow ticket answer "$ap" spec "1) gold and blue"
flow ticket answer "$ns" spec "1) quiet" >/dev/null
expect_out "loop-next: a spec answered after it was saved, for the architect to apply" "^next	$ap	Spec answered	apply$" flow ticket loop-next M4
expect_out "...each such spec" "^then	$ns	Spec answered, nothing saved	apply$" flow ticket loop-next M4
expect_not "...not one saved after its answers (applied, a new question left)" "	$an	" flow ticket loop-next M4
expect_not "...and only with spec.approval=auto" "	$ap	" env FLOW_SPEC_APPROVAL=lead flow ticket loop-next M4
expect_out "the questions list marks answers the spec has not applied" "^spec	$ap	Spec answered	1\. Which rarity colors\?	y$" flow ticket questions --tsv
expect_out "...and no longer the ones it applied" "^spec	$an	Spec answered before its save	2\. Which sound\?	$" flow ticket questions --tsv
mq=$(newnum "Spec questions over lines") && mn=$(newnum "Spec questions none")
flow ticket set "$mq" spec >/dev/null && spec_body "$mq" '1. Which later ticket ports the two intents (ClientEnvelope tag 49) and
   the cancel flow? Recommended: #98, no rule depends on it.
2. Should none of the buildings unlock early?
   - Option A: yes, at level 1
   - Option B: no
lazy continuation of 2

A paragraph after the questions.'
flow ticket set "$mn" spec >/dev/null && spec_body "$mn" '- **None** (all answered)'
expect_out "a spec question over several lines is listed whole (#45)" \
  "^spec	$mq	Spec questions over lines	1\. Which later ticket ports the two intents \(ClientEnvelope tag 49\) and the cancel flow\? Recommended: #98, no rule depends on it\.	$" flow ticket questions --tsv
expect_out "...its sub-items and the lines right under it are part of it" \
  "^spec	$mq	Spec questions over lines	2\. Should none of the buildings unlock early\? - Option A: yes, at level 1 - Option B: no lazy continuation of 2	$" flow ticket questions --tsv
expect_out "...counted once each (a question that says none is one; a paragraph after a blank line is not)" '^2$' \
  bash -c 'flow ticket questions --tsv | grep -c "^spec	$0	"' "$mq"
expect_in "...so approval waits for both" "#$mq still has 2 open question\(s\)" flow ticket approve "$mq"
expect_not "an item that is none, in any form, is not a question" "	$mn	" flow ticket questions --tsv
gh issue close "$mq" >/dev/null && gh issue close "$mn" >/dev/null
expect_out "dry run: the answers are applied first" "^First: #$ap Spec answered \(its spec's questions are answered: the architect applies the answers first\)$" \
  env PATH="$FC" flow loop M4 --dry-run
: >"$WORK/claude-args"
out=$(env PATH="$FC" FAKE_CLAUDE_SPEC="$ns=nosave" flow loop M4 --max 4 2>&1)
expect_out "the answered spec gets its spec session" "^#$ap Spec answered: applying the answers to its spec questions \(" printf '%s\n' "$out"
expect_out "...through /flow:spec, which applies the answers to a written spec" "^/flow:spec $ap$" cat "$WORK/claude-args"
expect_out "...then approved" "#$ap Spec answered: spec written, approved automatically" printf '%s\n' "$out"
expect_out "...and implemented" "#$ap Spec answered: done" printf '%s\n' "$out"
expect_out "a spec session that saved nothing leaves its questions" "#$ns Spec answered, nothing saved: its spec has 1 open question\(s\) for the lead" printf '%s\n' "$out"
expect_out "...and runs once in a run, not again and again" '^1$' grep -c "^/flow:spec $ns$" "$WORK/claude-args"
expect_out "...recorded with its questions" '^questions ' last_run "$ns"
expect_out "the report: the answers wait, and the next run applies them" \
  "^- #$ns Spec answered, nothing saved: 1\. How loud\? \(answers posted: the next run applies them\)$" printf '%s\n' "$out"
expect_out "...it says so with the lead's review too" "^- #$ns Spec answered, nothing saved: 1\. How loud\? \(answers posted: /flow:spec $ns\)$" \
  env PATH="$FC" FLOW_SPEC_APPROVAL=lead bash -c 'sed -i.bak "/^spec\.approval=/d" .flow/config && rm -f .flow/config.bak && flow loop report; git checkout -q -- .flow/config'
git switch -q main
flow ticket set "$ns" blocked >/dev/null  # out of the way
# --watch: a spec whose answers its session did not apply is not taken again by each run of the watch, only once
# its ticket changes on GitHub (#44).
nw=$(mk4 "Spec held by the watch")
flow ticket set "$nw" spec >/dev/null && spec_body "$nw" "1. How fast?"
sleep 1  # the answers come after the save, in GitHub's time (seconds)
flow ticket answer "$nw" spec "1) fast" >/dev/null
: >"$WORK/claude-args"
env PATH="$FC" FAKE_CLAUDE_SPEC="$nw=nosave" FLOW_LOOP_WATCH_SECONDS=1 FLOW_LOOP_WATCH_IDLE=120 flow loop M4 --watch >"$WORK/held.out" 2>&1 &
lp=$!
until_watching
sleep 3  # a few checks
expect_out "a watch runs the spec whose answers its session did not apply once" '^1$' grep -c "^/flow:spec $nw$" "$WORK/claude-args"
expect_out "...then waits for a change on its ticket" "^Now: waiting for .*a change on #$nw \(answers its spec session did not apply\)\.$" flow loop status
flow ticket log "$nw" "Lead: the answer stands" >/dev/null
for k in $(seq 1 120); do (($(grep -c "^/flow:spec $nw$" "$WORK/claude-args") >= 2)) && break; sleep 0.5; done
expect_out "...and runs it again once its ticket changed on GitHub" "^flow loop: #$nw Spec held by the watch can go on: run 2 of the watch starts\.$" cat "$WORK/held.out"
until_watching
sleep 2
flow loop stop >/dev/null
wait "$lp"
expect_out "...once" '^2$' grep -c "^/flow:spec $nw$" "$WORK/claude-args"
flow ticket set "$nw" blocked >/dev/null  # out of the way
git switch -q main
nd=$(mk4 "Spec answered, left unclean")
flow ticket set "$nd" spec >/dev/null && spec_body "$nd" "1. How fast?"
sleep 1
flow ticket answer "$nd" spec "1) slow" >/dev/null
out=$(env PATH="$FC" FAKE_CLAUDE_JSON=1 FAKE_CLAUDE_SPEC="$nd=dirty" flow loop M4 --max 1 2>&1)
expect_out "an answered spec whose session ran but left the checkout unclean is not finished" "#$nd Spec answered, left unclean: not finished" printf '%s\n' "$out"
expect_out "...recorded as not finished, so two such runs set it aside (a session that ran, though its ticket stays in spec)" \
  '^not-finished ' last_run "$nd"
expect_out "...and, when only untracked files are left, says to .gitignore build output" \
  "Only untracked files are left \(spec-dirty-$nd\.txt\): if they are build output or caches, add them to \.gitignore" printf '%s\n' "$out"
rm -f "spec-dirty-$nd.txt"
flow ticket set "$nd" blocked >/dev/null  # out of the way
git switch -q main
sp=$(mk4 "Spec, then a stop")
out=$(env PATH="$FC" FAKE_CLAUDE_SPEC="$sp=stop" flow loop M4 --max 2 2>&1)
expect_out "flow loop stop during a spec session: the spec step finishes, approved" "#$sp Spec, then a stop: spec written, approved automatically" printf '%s\n' "$out"
expect_not "...but the ticket is not implemented in this run" "#$sp Spec, then a stop: implementing" printf '%s\n' "$out"
expect_out "...the report says the next run implements it" "^Stopped: stopped by flow loop stop after #$sp's spec \(approved automatically\): the next run implements it\.$" printf '%s\n' "$out"
expect_out "...left ready" "^#$sp +ready " flow ticket list
flow ticket set "$sp" blocked >/dev/null  # out of the way
git switch -q main
# A spec written in the run that needs something this machine lacks: no implement session (#45).
mkt() { local t; t=$(newnum "$2") && N="$t" M="$1" python3 -c '
import json, os; p = os.environ["FAKE_GH_STATE"]; s = json.load(open(p))
for i in s["issues"]:
    if i["number"] == int(os.environ["N"]): i["milestone"] = {"title": os.environ["M"]}
json.dump(s, open(p, "w"))' && echo "$t"; }
pn=$(mkt M18 "Spec needs setup") && pn2=$(mkt M18 "Spec after that")
: >"$WORK/claude-args"
out=$(env PATH="$FC" FAKE_CLAUDE_SPEC="$pn=needs" flow loop M18 --max 1 2>&1)
expect_out "a spec the loop just wrote needs setup: its ticket is not implemented" "^#$pn Spec needs setup: skipped, needs setup: LOOP_TEST_MISSING is not set" printf '%s\n' "$out"
expect_not "...(no session)" "^/flow:implement $pn$" cat "$WORK/claude-args"
expect_out "...approved and ready for the next run" "^#$pn +ready " flow ticket list
expect_out "...and its spec session counts against --max" '^Stopped: reached --max 1\.$' printf '%s\n' "$out"
git switch -q main
flow ticket set "$pn" blocked >/dev/null && flow ticket set "$pn2" blocked >/dev/null  # out of the way
# Questions that no rule or number depends on: the loop goes on with the architect's recommendation (#45).
REC='1. **[no rule or number]** Which later ticket ports
   the other intent? **Recommended:** #98 (it owns the envelope).'
rq() { local t; t=$(mkt M19 "$1") && flow ticket set "$t" spec >/dev/null && printf '%s\n\n### Open questions\n%s\n' "$2" "$3" | flow ticket section "$t" Spec >/dev/null && echo "$t"; }
r1=$(rq "Rec all" "Ports one (recommended, question 1).
### Tests
One." "$REC
2. [no rule or number] Where does the note go? Recommended: ARCHITECTURE.md (the others are there).")
r2=$(rq "Rec and a number" "Spec." "$REC
2. How many coins? Recommended: 50 (the other chests).")
r3=$(rq "Rec left open" "Ports it (open question 1)." "$REC")
r4=$(rq "Rec without an answer" "Spec." "1. [no rule or number] Which later ticket ports it?")
r5=$(rq "Rec answered" "Spec." "$REC")
sleep 1  # the answer comes after the save, in GitHub's time (seconds)
flow ticket answer "$r5" spec "1) #97" >/dev/null
expect_out "a recommendation is not taken by /flow:spec with the lead there" "#$r1: the spec has 2 open question" flow ticket spec-done "$r1"
expect_not "...nor offered to a loop that leaves questions to the lead" "	$r1	" flow ticket loop-next M19
nexts=$(FLOW_TAKE_RECOMMENDED=1 flow ticket loop-next M19)
expect_out "loop-next: a written spec whose only questions have such recommendations is approved" "^next	$r1	Rec all	approve$" printf '%s\n' "$nexts"
expect_not "...not with a question about a number left, not one the spec's text leaves open, not one without an answer" "	($r2|$r3|$r4)	" printf '%s\n' "$nexts"
expect_out "...and the lead's own answer is applied instead" "^then	$r5	Rec answered	apply$" printf '%s\n' "$nexts"
expect_not "...never with the lead's review" "	$r1	" env FLOW_SPEC_APPROVAL=lead FLOW_TAKE_RECOMMENDED=1 flow ticket loop-next M19
for n in "$r2" "$r3" "$r4" "$r5"; do
  expect_out "spec-done leaves #$n's questions to the lead or its answers" 'open question\(s\) for the lead' env FLOW_TAKE_RECOMMENDED=1 flow ticket spec-done "$n"
  expect_not "...with no decision recorded" 'Decision D' flow ticket show "$n"
done
flow ticket decide "$r1" "[recommended] Which later ticket ports the other intent? -> #98 (it owns the envelope)." >/dev/null  # a run stopped halfway
out=$(FLOW_TAKE_RECOMMENDED=1 flow ticket spec-done "$r1" 2>&1)
expect_out "spec-done goes on with the recommendations" "^#$r1: no rule or number depends on .* \(D1, D2: the lead confirms or changes it\)$" printf '%s\n' "$out"
expect_out "...and approves the spec" "^#$r1: spec -> ready" printf '%s\n' "$out"
expect_out "...each a [recommended] decision" "^decision	$r1	Rec all	D2: \[recommended\] Where does the note go\? -> ARCHITECTURE\.md \(the others are there\)\.	" flow ticket questions --tsv
expect_out "...recorded once, also after a run that stopped halfway" '^2$' sh -c "flow ticket show $r1 | grep -c 'Decision D'"
body=$(gh issue view "$r1" --json body --jq .body)
expect_out "...the questions kept in the spec with their decisions" "went on with the architect.s recommendations: 1 is D1, 2 is D2\. The lead confirms or changes them\.$" printf '%s\n' "$body"
expect_out "...under their own heading, with none left open" '### Tests One\. +### Recommended answers .*1\. \*\*\[no rule or number\]\*\* Which .*### Open questions none' bash -c 'tr "\n" " " <<<"$1"' _ "$body"
for n in "$r1" "$r2" "$r3" "$r4" "$r5"; do flow ticket set "$n" blocked >/dev/null; done  # out of the way
r6=$(mkt M19 "Rec by the loop")
: >"$WORK/claude-args"
out=$(env PATH="$FC" FAKE_CLAUDE_SPEC="$r6=recommended" flow loop M19 --max 1 2>&1)
expect_out "without --answer such a question waits for the lead" "^#$r6 Rec by the loop: its spec has 1 open question\(s\) for the lead" printf '%s\n' "$out"
expect_not "...and the session is not told otherwise" 'goes on with the recommendation' cat "$WORK/claude-args"
git switch -q main
flow ticket set "$r6" todo >/dev/null
: >"$WORK/claude-args"
out=$(env PATH="$FC" FAKE_CLAUDE_SPEC="$r6=recommended" flow loop M19 --max 1 --answer 2>&1)
expect_out "--answer: the spec session's spec-done goes on with it" "no rule or number depends on" cat "$WORK/spec-done-$r6"
expect_out "...the session told so" 'Recommended:" answer needs no research' cat "$WORK/claude-args"
expect_out "...and the ticket is implemented" "^#$r6 Rec by the loop: done" printf '%s\n' "$out"
expect_out "the report lists the recommendations it went on with" '^Recommended \(the architect.s own answers' printf '%s\n' "$out"
expect_out "...with what is built on them" \
  "^- #$r6 Rec by the loop: D1: Which later ticket ports the other intent\? -> #98 \(it owns the envelope\)\. \[its spec and code use it: check before merging\]$" printf '%s\n' "$out"
expect_out "...also at the PR" "^- #$r6 Rec by the loop: gh pr create .* \(built on recommended D1: check them first\)$" printf '%s\n' "$out"
expect_not "...and not again under Decide" '^Decide ' printf '%s\n' "$out"
git switch -q main
echo "loop.questions=recommended" >>.flow/config && git commit -qm "Recommendations only" .flow/config
expect_out "loop.questions=recommended: dry run says so" 'Open questions that no rule or number depends on do not wait' env PATH="$FC" flow loop M19 --dry-run
expect_out "...other questions still wait for the lead" 'questions: the ticket waits for the lead' env PATH="$FC" flow loop M19 --dry-run
git reset -q --hard HEAD~1
for n in "$pn" "$pn2" "$r1" "$r2" "$r3" "$r4" "$r5" "$r6"; do drop_branches "$n"; done
N="$an" python3 -c '
import json, os, re; p = os.environ["FAKE_GH_STATE"]; s = json.load(open(p))
for i in s["issues"]:
    if i["number"] == int(os.environ["N"]): i["body"] = re.sub(r"\n<!-- flow: spec saved [^ ]+ -->\n", "\n", i["body"])
json.dump(s, open(p, "w"))'
expect_out "a spec saved before the saved time existed counts its answers as new" "	$an	Spec answered before its save	apply$" flow ticket loop-next M4
N="$an" python3 -c '
import json, os; p = os.environ["FAKE_GH_STATE"]; s = json.load(open(p))
for i in s["issues"]:
    if i["number"] == int(os.environ["N"]): i["comments"][-1]["createdAt"] = "2099-01-01T00:00:00Z"
json.dump(s, open(p, "w"))'
spec_body "$an" "2. Which sound?"
expect_out "a spec's saved time is never before the issue's last comment (a clock behind GitHub's)" \
  '^<!-- flow: spec saved 2099-01-01T00:00:00Z -->$' gh issue view "$an" --json body --jq .body
expect_not "...so the answers it applied do not look new" "	$an	" flow ticket loop-next M4
git switch -q main
grep -v '^spec\.approval=' .flow/config >.flow/config.tmp && mv .flow/config.tmp .flow/config && git commit -qm "The lead reviews specs again" .flow/config && git push -q origin main
for n in "$sw" "$sa" "$sq" "$sd" "$sx" "$sl" "$sb" "$ss" "$sk" "$ap" "$an" "$ns" "$nd" "$sp"; do drop_branches "$n"; done
rm -rf .ticket-drafts/loop "$WORK/claude-args"
cp "$WORK/gh-before-auto.json" "$FAKE_GH_STATE"

# --------------------------------------------------------------------------------------------------
group "Decisions and context (the big picture)"
cp "$FAKE_GH_STATE" "$WORK/gh-before-context.json"
git switch -q main
set_ms() { N="$1" MS="$2" python3 -c '
import json, os; p = os.environ["FAKE_GH_STATE"]; s = json.load(open(p))
for i in s["issues"]:
    if i["number"] == int(os.environ["N"]): i["milestone"] = {"title": os.environ["MS"]}
json.dump(s, open(p, "w"))'; }
base_t=$(newnum "Context base" --feature F01)
mid_t=$(newnum "Context middle" --feature F01 "$base_t")
done_t=$(newnum "Context merged" --feature F01)
top_t=$(newnum "Context top" --feature F01 "$mid_t" "$done_t")
later_t=$(newnum "Context later" --feature F03 "$top_t")
sib_t=$(newnum "Context sibling") && set_ms "$sib_t" M1
other_t=$(newnum "Context elsewhere")
expect_out "decide records D1 on the ticket" "^#$base_t: recorded D1" flow ticket decide "$base_t" "Grid cells are 1 unit (same as the map)"
expect_out "...and D2 next" "^#$base_t: recorded D2" flow ticket decide "$base_t" "Building ids are snake_case"
flow ticket decide "$mid_t" "Timers tick in server seconds" >/dev/null
flow ticket decide "$other_t" "Logs go to the console" >/dev/null
flow ticket decide "$other_t" "Errors show as toasts" >/dev/null
flow ticket decide "$other_t" "Toasts stay 2 s on screen" >/dev/null
flow ticket decide 2 "Upgrade buttons sit under the building" >/dev/null
flow ticket decide "$sib_t" "Screens fade in" >/dev/null
expect_out "...as a comment on the issue" "^Decision D1: Grid cells are 1 unit \(same as the map\)$" flow ticket show "$base_t"
expect_out "proposed decisions are listed for the lead" "^- #$base_t Context base: D1: Grid cells are 1 unit" cat shared-specs/OPEN-QUESTIONS.md
expect_out "...in their own section" '^## Decisions to confirm' cat shared-specs/OPEN-QUESTIONS.md
expect_out "...and counted apart from the open questions" '^[0-9]+ open question\(s\), 8 decision\(s\) to confirm' flow ticket questions
expect_out "...also in OPEN-QUESTIONS.md" '\*\*8 decision\(s\) to confirm\.\*\*' cat shared-specs/OPEN-QUESTIONS.md
expect_out "answering ok confirms a decision" "^#$base_t: D1 confirmed$" flow ticket answer "$base_t" d1 "OK."
flow ticket set "$mid_t" in-progress >/dev/null
out=$(flow ticket answer "$base_t" D2 "use numeric ids" 2>&1)
expect_out "any other answer changes it, and says the ticket's code needs a fix" "^#$base_t: D2 changed: later tickets follow your answer" printf '%s\n' "$out"
expect_out "...naming the tickets that may follow the old one (depending on it, or the same feature)" \
  "may follow the old decision too .*#$mid_t \(in-progress\)" printf '%s\n' "$out"
expect_not "...not the ones still to do" "#$top_t \(" printf '%s\n' "$out"
flow ticket set "$mid_t" todo >/dev/null
expect_out "common approvals confirm too" "^#$other_t: D3 confirmed$" flow ticket answer "$other_t" D3 "Looks good, thanks!"
expect_out "an ok with a change after it is a change" "^#$other_t: D2 changed" flow ticket answer "$other_t" D2 $'ok\nbut make them red'
expect_out "...kept whole, on one line" "^#$other_t D2 \[changed\] Errors show as toasts -> the lead: ok but make them red  " flow ticket decisions
expect_rc "answering a decision the ticket does not have is refused" 1 flow ticket answer "$base_t" D3 ok
expect_in "...saying how many it has" "#$base_t has no D3 \(it has 2\)" flow ticket answer "$base_t" D3 ok
expect_rc "...and so is a question it does not have" 1 flow ticket answer "$base_t" Q1 "yes"
expect_rc "...or a lead point" 1 flow ticket answer "$base_t" L1 "yes"
expect_not "...posting nothing" 'Answer (D3|Q1|L1)' flow ticket show "$base_t" --all
expect_out "answered decisions leave the list for the lead" '^[0-9]+ open question\(s\), 4 decision\(s\) to confirm' flow ticket questions
expect_not "...and OPEN-QUESTIONS.md" 'Grid cells|snake_case|Toasts stay' cat shared-specs/OPEN-QUESTIONS.md
expect_out "decisions: a confirmed one" "^#$base_t D1 \[confirmed\] Grid cells are 1 unit" flow ticket decisions
expect_out "...a changed one with the lead's answer" "^#$base_t D2 \[changed\] Building ids are snake_case -> the lead: use numeric ids" flow ticket decisions
expect_out "...and a proposed one" "^#$mid_t D1 \[proposed\] Timers tick in server seconds" flow ticket decisions
expect_rc "decide needs a text" 1 flow ticket decide "$base_t"

out=$(flow ticket context "$top_t" 2>&1)
expect_out "context: the ticket" "^# Context for #$top_t Context top \(todo\)$" printf '%s\n' "$out"
expect_out "...its milestone and feature" '^## Milestone M1, feature F01$' printf '%s\n' "$out"
expect_out "...the feature's row in the brief" '^Feature F01: \(no name\) \(priority must\)$' printf '%s\n' "$out"
expect_out "...the brief's constraints" '^- Small team, one Claude Pro plan per dev\.$' printf '%s\n' "$out"
expect_out "...the milestone's tickets, marking its dependencies all the way down" "^- #$base_t Context base \[todo\] \(dependency\)$" printf '%s\n' "$out"
expect_out "...and itself" "^- #$top_t Context top \[todo\] <- this ticket$" printf '%s\n' "$out"
expect_out "...later tickets in other milestones that depend on it" "^Later tickets in other milestones that depend on this one: #$later_t Context later$" printf '%s\n' "$out"
expect_out "...a dependency without a branch: nothing built yet" "^- #$mid_t Context middle: todo, no branch yet" printf '%s\n' "$out"
expect_out "...the decisions of its dependencies, labelled" "^- #$base_t D1 \[confirmed, dependency\]: Grid cells are 1 unit" printf '%s\n' "$out"
expect_out "...a changed one with what the lead wants instead" "^- #$base_t D2 \[changed, dependency\]: Building ids are snake_case -> the lead: use numeric ids$" printf '%s\n' "$out"
expect_out "...those of the same feature" "^- #2 D1 \[proposed, same feature\]: Upgrade buttons sit under the building$" printf '%s\n' "$out"
expect_out "...of the same milestone" "^- #$sib_t D1 \[proposed, same milestone\]: Screens fade in$" printf '%s\n' "$out"
expect_out "...and other tickets' decisions too" "^- #$other_t D1 \[proposed, other\]: Logs go to the console$" printf '%s\n' "$out"
expect_rc "...in that order" 0 awk '/, dependency\]/ { d = NR } /, same feature\]/ { f = NR } /, same milestone\]/ { m = NR } /, other\]/ { o = NR }
  END { exit !(d && f && m && o && d < f && f < m && m < o) }' <<<"$out"
expect_out "...and not approved yet: nothing to compare" '^Not approved yet\.$' printf '%s\n' "$out"
prev2=$(flow ticket list | awk '$1 == "#2" { print $2 }')
flow ticket set 2 blocked >/dev/null
expect_out "a blocked ticket's decisions say so (its work may still change)" "^- #2 D1 \[proposed, same feature, ticket blocked\]: Upgrade buttons" flow ticket context "$top_t" --decisions
flow ticket set 2 "$prev2" >/dev/null
expect_out "a dependency's context marks the tickets that depend on it" "^- #$top_t Context top \[todo\] \(depends on this one\)$" flow ticket context "$mid_t"
expect_out "context --decisions: only the decisions" '^## Decisions$' flow ticket context "$top_t" --decisions
expect_not "...nothing else" '^# Context|^## Dependencies' flow ticket context "$top_t" --decisions
expect_rc "context of a ticket that does not exist fails" 1 flow ticket context 999
N="$other_t" python3 -c '
import json, os; p = os.environ["FAKE_GH_STATE"]; s = json.load(open(p))
for i in s["issues"]:
    if i["number"] == int(os.environ["N"]):
        i["comments"] += [{"body": "Decision D%d: filler %d" % (k, k), "createdAt": "2021-01-01T00:00:00Z", "author": {"login": "alice"}} for k in range(4, 45)]
json.dump(s, open(p, "w"))'
out=$(flow ticket context "$top_t" 2>&1)
expect_out "at most 40 decisions, saying how many more without guessing where they are from" '^\(9 more: flow ticket decisions\)$' printf '%s\n' "$out"
expect_out "...the closest ones kept" "^- #$base_t D1 \[confirmed, dependency\]" printf '%s\n' "$out"
out=$(flow ticket context "$top_t" --decisions 2>&1)
expect_out "the review's part has only the decisions that concern the ticket" "^- #$sib_t D1 \[proposed, same milestone\]" printf '%s\n' "$out"
expect_not "...not other features' and milestones'" 'Logs go to the console|filler' printf '%s\n' "$out"
expect_out "...which it counts" '^\(44 of other features and milestones: flow ticket decisions\)$' printf '%s\n' "$out"

# The spec of $top_t is approved (long ago); since then $done_t was merged, $mid_t got a commit on its branch,
# the design docs changed and decisions were recorded. Merged means on origin's default branch (restored after).
flow ticket set "$top_t" ready >/dev/null
approve_at() { N="$top_t" AT="$1" python3 -c '
import json, os; p = os.environ["FAKE_GH_STATE"]; s = json.load(open(p))
for i in s["issues"]:
    if i["number"] == int(os.environ["N"]):
        for c in i["comments"]:
            if c["body"].endswith("-> ready"): c["createdAt"] = os.environ["AT"]
json.dump(s, open(p, "w"))'; }
approve_at 2020-01-01T00:00:00Z
ctx_origin=$(git rev-parse origin/main)
git switch -q -c ctx-merged origin/main
echo done >ctx-done.txt && git add ctx-done.txt && git commit -qm "Context merged (#$done_t)"
gh issue close "$done_t" >/dev/null
printf '\n## Building\nPlacing buildings (F01) on the grid.\n' >>shared-specs/GDD.md
awk '/^- \*\*M1:\*\*/ { print "- **M1:** place and upgrade buildings end to end"; next } { print }' shared-specs/BRIEF.md >"$WORK/brief.md"
cp "$WORK/brief.md" shared-specs/BRIEF.md
git commit -qam "GDD: building grid"
git switch -q -c "story/$mid_t-context-middle"
echo mid >ctx-mid.txt && git add ctx-mid.txt && git commit -qm "Context middle (#$mid_t)"
# A design-doc change written before the approval but merged after it (a merge commit, as GitHub merges).
git switch -q -c ctx-doc ctx-merged
echo "Old draft line." >>shared-specs/ECONOMY.md && git add shared-specs/ECONOMY.md
GIT_AUTHOR_DATE=2019-12-01T00:00:00Z GIT_COMMITTER_DATE=2019-12-01T00:00:00Z git commit -qm "Economy draft from before the approval"
git switch -q ctx-merged && git merge -q --no-ff ctx-doc -m "Merge the economy draft" && git push -q origin HEAD:main
# The dependency's branch takes in the default branch: a merge, not a change of its own.
git switch -q "story/$mid_t-context-middle" && git merge -q --no-ff ctx-merged -m "Merge main into the middle ticket"
git switch -q ctx-merged
# A teammate pushed a branch for a dependency of another ticket; this clone has not fetched it.
remote_t=$(newnum "Context remote")
uses_t=$(newnum "Context uses remote" "$remote_t")
(cd "$WORK/teammate" && git fetch -q origin && git switch -q -c "story/$remote_t-context-remote" origin/main &&
  git commit -q --allow-empty -m "Context remote (#$remote_t)" && git push -q origin "story/$remote_t-context-remote")
expect_out "context fetches first: a dependency a teammate just pushed has a branch" \
  "^- #$remote_t Context remote: todo, not merged; its commits are on origin/story/$remote_t-context-remote only" flow ticket context "$uses_t"
flow ticket set "$top_t" blocked >/dev/null && flow ticket set "$top_t" ready >/dev/null
out=$(flow ticket context "$top_t" 2>&1)
expect_out "the milestone's goal from the brief" '^Goal of M1: place and upgrade buildings end to end$' printf '%s\n' "$out"
expect_out "where the design docs name the feature" '^- shared-specs/GDD\.md:[0-9]+ \(## Building\)$' printf '%s\n' "$out"
expect_out "a merged dependency, with the files it changed" "^- #$done_t Context merged: done \(merged [0-9-]+\)$" printf '%s\n' "$out"
expect_out "...(its commits named with the ticket)" '^  changed 1 file\(s\): ctx-done\.txt$' printf '%s\n' "$out"
expect_out "an unmerged one: where its commits are" "^- #$mid_t Context middle: todo, not merged; its commits are on story/$mid_t-context-middle only" printf '%s\n' "$out"
expect_out "...and what it changed" '^  changed 1 file\(s\): ctx-mid\.txt$' printf '%s\n' "$out"
expect_out "since the approval: the spec's approval, not the unblocking after it" '^## Since the spec was approved \(2020-01-01\)$' printf '%s\n' "$out"
expect_out "...a dependency merged since" "^- #$done_t was merged after this spec was approved" printf '%s\n' "$out"
expect_out "...a dependency's own commits since (not its merges of the default branch)" \
  "^- #$mid_t has 1 commit\(s\) on story/$mid_t-context-middle since this spec was approved" printf '%s\n' "$out"
expect_out "...design docs changed on the default branch" '^- Design docs or data changed on origin/main:$' printf '%s\n' "$out"
expect_out "...naming the commits" '^  - [0-9a-f]+ [0-9-]+ GDD: building grid$' printf '%s\n' "$out"
expect_out "...and a change written before the approval but merged after it" '^  - [0-9a-f]+ [0-9-]+ Merge the economy draft$' printf '%s\n' "$out"
expect_out "...decisions of related tickets recorded since" "^- Decisions recorded or changed since \(see Decisions\): #2 D1, #$base_t D1, #$base_t D2, #$mid_t D1, #$sib_t D1:" printf '%s\n' "$out"
expect_not "...not those of unrelated tickets" "^- Decisions recorded or changed since.*#$other_t " printf '%s\n' "$out"
git switch -q "story/$mid_t-context-middle" && git switch -q -c "story/$top_t-context-top"
expect_out "on a branch built on the dependency's: it says so" "^- #$mid_t Context middle: todo, not merged; this branch has its commits" flow ticket context "$top_t"
git switch -q ctx-merged
approve_at 2099-01-01T00:00:00Z
expect_out "a spec approved after all that: nothing to check" '^Nothing changed that the spec could not know\.$' flow ticket context "$top_t"
approve_at 2020-01-01T00:00:00Z
# Many doc commits and mentions since the approval: still the whole context, with the first 8 of each.
python3 - "$(git rev-parse HEAD)" <<'FASTIMPORT' | git fast-import --quiet
import sys
parent = sys.argv[1]
for k in range(300):
    data = "".join("Line %d mentions F01.\n" % i for i in range(k + 12))
    msg = "Economy tweak %d with a long enough subject to fill the pipe quickly\n" % k
    print("commit refs/heads/ctx-merged")
    print("committer T <t@example.com> %d +0000" % (1900000000 + k))
    print("data %d" % len(msg.encode()))
    sys.stdout.write(msg)
    if k == 0:
        print("from %s" % parent)
    print("M 100644 inline shared-specs/ECONOMY.md")
    print("data %d" % len(data.encode()))
    sys.stdout.write(data)
    print()
FASTIMPORT
git reset -q --hard ctx-merged && git push -q origin HEAD:main
out=$(flow ticket context "$top_t" 2>&1); rc=$?
expect_rc "many design-doc commits and mentions: the context still runs to the end" 0 test "$rc" -eq 0
expect_out "...with all its parts" '^## Since the spec was approved' printf '%s\n' "$out"
expect_out "...the first 8 doc commits" '^8$' bash -c 'grep -c "^  - [0-9a-f]* [0-9-]* Economy tweak" <<<"$1"' _ "$out"
expect_out "...and the first 8 mentions, saying how many more" '^  \([0-9]+ more: grep -n F01 shared-specs/\*\.md\)$' printf '%s\n' "$out"
echo "// change" >>sim/Runtime/LocalServer.cs
flow review prepare "$top_t" >/dev/null
expect_out "the review input has the decisions to follow" '^=== DECISIONS \(flow ticket context' cat ".ticket-drafts/$top_t-review-input.md"
expect_out "...with the lead's changes" "D2 \[changed, dependency\]: Building ids are snake_case -> the lead: use numeric ids" cat ".ticket-drafts/$top_t-review-input.md"
printf 'MAJOR: x\nVERDICT: CHANGES_REQUESTED\n' >".ticket-drafts/$top_t-review.md"
flow review post "$top_t" >/dev/null
flow review prepare "$top_t" >/dev/null
expect_out "...and so does the recheck" '^=== DECISIONS \(flow ticket context' cat ".ticket-drafts/$top_t-review-input.md"
git checkout -q -- sim/Runtime/LocalServer.cs && rm -f .ticket-drafts/"$top_t"-review*
expect_out "implement reads the context before coding" 'flow ticket context \$ARGUMENTS' cat "$FLOW/commands/implement.md"
expect_out "...and records decisions later tickets must follow" 'flow ticket decide \$ARGUMENTS' cat "$FLOW/commands/implement.md"
expect_out "the architect reads it too" 'flow ticket context <N>' cat "$FLOW/agents/architect.md"
expect_out "the reviewer checks the change against the decisions" 'contradicts a decision' cat "$FLOW/agents/reviewer.md"
expect_out "...and only the lead departs from a confirmed or changed one" 'only the lead departs from it' cat "$FLOW/agents/reviewer.md"
git switch -q main
git branch -q -D ctx-merged ctx-doc "story/$mid_t-context-middle" "story/$top_t-context-top"
git push -q -f origin "$ctx_origin:main"
git push -q origin --delete "story/$remote_t-context-remote"
cp "$WORK/gh-before-context.json" "$FAKE_GH_STATE"
flow ticket sync >/dev/null

# --------------------------------------------------------------------------------------------------
group "Upstream (flowshop issues)"
printf 'Problem: specs list must-fail cases an earlier check rejects.\nEvidence: #3, #5\n' >.ticket-drafts/up-1.md
expect_out "upstream files an issue in the flowshop repo" 'Filed: https://github.com/o7k7/flowshop/issues/1' \
  flow upstream "Check must-fail order" --file .ticket-drafts/up-1.md
expect_rc "the issue says where it came from" 0 python3 -c '
import json, os; s = json.load(open(os.environ["FAKE_GH_STATE"])); b = s["repos"]["o7k7/flowshop"][0]["body"]
assert "Evidence: #3, #5" in b and "(flow " in b and "acme/game" not in b, b  # a public issue never names the project'
expect_rc "the same title again is refused" 1 flow upstream "check must-fail ORDER" --file .ticket-drafts/up-1.md
echo "upstream=acme/flowshop" >>.flow/config
expect_out "upstream= in .flow/config picks the repo" 'acme/flowshop/issues/1' flow upstream "Another" --file .ticket-drafts/up-1.md
sedi '/^upstream=/d' .flow/config
: >.ticket-drafts/empty.md
expect_rc "empty text is refused" 1 flow upstream "Empty" --file .ticket-drafts/empty.md

# --------------------------------------------------------------------------------------------------
group "Health check"
cat >shared-specs/HEALTH.md <<'HEALTH'
# Health check

Checked: 2000-01-01 (previous: never).

## Findings

H1. [act] Sawmill cost differs between ECONOMY.md and the data (drift)
   Evidence: ECONOMY.md vs balance.json
   Decision:
H2. [watch] Ticket waiting in spec
   Decision: later - answers come Monday
HEALTH
n=$(flow ticket new "Health probe closed" | grep -oE '^#[0-9]+' | tr -d '#') && gh issue close "$n"
s=$(flow ticket new "Stale probe" | grep -oE '^#[0-9]+' | tr -d '#')
python3 -c '
import datetime, json, os, sys
p = os.environ["FAKE_GH_STATE"]; s = json.load(open(p)); n = int(sys.argv[1])
old = (datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(days=10)).strftime("%Y-%m-%dT%H:%M:%SZ")
for it in s["issues"]:
    if it["number"] == n:
        it["labels"] = [{"name": "status:in-progress"}]; it["assignees"] = [{"login": "alice"}]; it["updatedAt"] = old
json.dump(s, open(p, "w"))' "$s"
expect_out "a check is due 7+ days after the last one, with tickets closed since" 'Health check due: last one 2000-01-01' flow health due
expect_out "prepare writes the facts file" 'Wrote \.ticket-drafts/health-input\.md' flow health prepare
expect_out "facts: a stale claim" "#$s Stale probe \[in-progress, @alice\]: no update for 1[0-9] days" cat .ticket-drafts/health-input.md
expect_out "facts: milestone status" '\| Milestone \| Done' cat .ticket-drafts/health-input.md
expect_out "facts: tickets closed since the last check" 'Health probe closed \(closed' cat .ticket-drafts/health-input.md
expect_out "facts: stack rules" "### Stack rules \\(flow-demo\\)" cat .ticket-drafts/health-input.md
expect_out "undecided findings are open questions" '^- H1\. \[act\] Sawmill' cat shared-specs/OPEN-QUESTIONS.md
expect_not "decided findings are not" '^- H2\.' cat shared-specs/OPEN-QUESTIONS.md
sedi 's/^Checked: 2000-01-01/Checked: '"$(date +%F)"'/' shared-specs/HEALTH.md
expect_rc "no reminder right after a check" 0 test -z "$(flow health due)"
gh issue close "$s" && rm shared-specs/HEALTH.md && flow ticket questions >/dev/null

# --------------------------------------------------------------------------------------------------
group "flow upgrade (existing project)"
L="$WORK/legacy"
mkdir -p "$L/shared-specs" "$L/.flow" "$L/.claude" && cd "$L" && git init -q
printf 'type=game\nstack=demo\n' >.flow/config
printf '# Brief\n\n## Pitch\nA game.\n\n## Status\n<!-- STATUS:BEGIN (generated by flow ticket, do not edit) -->\nold status\n<!-- STATUS:END -->\n' >shared-specs/BRIEF.md
echo "# Open questions" >shared-specs/OPEN-QUESTIONS.md
cat >.claude/settings.json <<'JSON'
{
  "enabledPlugins": { "flow@flowshop": true },
  "permissions": {
    "allow": ["Bash(flow ticket:*)", "Bash(flow-stack:*)", "Bash(npm test:*)"],
    "ask": ["Bash(flow ticket approve:*)"]
  }
}
JSON
git add -A && git commit -qm legacy
sedi 's/old status/newer status/' shared-specs/BRIEF.md
expect_out "not upgraded yet: a status-only BRIEF.md change does not block a switch" 'created story/2-upgrade-timer' flow ticket branch 2
git switch -q main
expect_in "doctor asks for the upgrade" 'old generated Status block' flow doctor --quick
expect_out "upgrade moves the Status block out of BRIEF.md" 'Status block replaced by a pointer' flow upgrade
expect_not "the block is gone" 'STATUS:BEGIN|old status' cat shared-specs/BRIEF.md
expect_out "BRIEF.md points to STATUS.md" 'Live progress: `shared-specs/STATUS\.md`' cat shared-specs/BRIEF.md
expect_rc "OPEN-QUESTIONS.md left git" 1 git ls-files --error-unmatch shared-specs/OPEN-QUESTIONS.md
expect_rc "but stays on disk" 0 test -f shared-specs/OPEN-QUESTIONS.md
expect_out "generated files are gitignored" '^shared-specs/STATUS\.md$' cat .gitignore
expect_out "stack= became stacks=" '^stacks=demo$' cat .flow/config
expect_out "min.flow raised to the installed version" "^min\.flow=$(flow version)$" cat .flow/config
expect_out "min.flow-demo set" "^min\.flow-demo=$(flow-stack-demo version)$" cat .flow/config
expect_rc "settings gain what new versions need and keep the project's own" 0 python3 -c '
import json; d = json.load(open(".claude/settings.json")); a = d["permissions"]["allow"]
assert "Bash(npm test:*)" in a and "Bash(flow health:*)" in a and "WebSearch" in a, a
assert "Bash(flow model:*)" in a, a
assert "Bash(flow usage:*)" in a, a
assert "Bash(flow-stack-demo:*)" in a and "Bash(flow-stack:*)" not in a, a
assert "Bash(flow upstream:*)" in d["permissions"]["ask"]
assert d["extraKnownMarketplaces"]["flowshop"]["source"]["repo"] == "o7k7/flowshop", d
assert d["model"] == "sonnet", d'
expect_out "it never commits" '^legacy$' git log -1 --format=%s
expect_out "rerun: nothing left to do" 'Already up to date' flow upgrade
python3 -c 'import json; p=".claude/settings.json"; d=json.load(open(p)); d["model"]="opus"; json.dump(d, open(p, "w"))'
expect_out "a project's own session model is kept" 'Already up to date' flow upgrade
expect_out "...as it was" '"model": "opus"' cat .claude/settings.json
expect_rc "upgrade refuses outside a flow project" 1 env FLOW_PROJECT_DIR="$WORK/plain" flow upgrade
cd "$P"

# --------------------------------------------------------------------------------------------------
group "Extension plugins (flow ext)"
old() { rm -rf "$WORK/old"; mkdir -p "$WORK/old/.flow" "$WORK/old/shared-specs" && cd "$WORK/old" && git init -q && printf "$1" >.flow/config; }
# A stack of the project's own (no such plugin): its commands are all it needs.
rm -rf "$WORK/own"; mkdir -p "$WORK/own" && cd "$WORK/own" && git init -q
expect_out "init with a stack no plugin exists for asks for the project's commands" 'No flow-api plugin: flow verify runs the project.s own commands' flow init app --stack api
expect_not "...and enables no plugin of that name" 'flow-api@flowshop|flow-stack-api' cat .claude/settings.json
expect_in "doctor FAILs while it has no commands" 'FAIL  stack api has no plugin and no commands' flow doctor --quick
printf 'api.check=echo linted\napi.test=echo tested\n' >>.flow/config
expect_in "...and is content with them" 'ok    stack api: the project.s own commands' flow doctor --quick
expect_out "flow verify runs them" '^linted$' flow verify check
expect_rc "a step it has no command for cannot run" 3 flow verify data
expect_in "...and the message names that step" 'add api\.data=<command> to \.flow/config' flow verify data
flow upgrade >/dev/null 2>&1
expect_not "upgrade adds no plugin for it either" 'flow-api@flowshop|flow-stack-api' cat .claude/settings.json
noweb() { env PATH="${PATH//"$WSTACK/bin:"/}" "$@"; }
expect_out "a plugin of this marketplace that is only missing here is still asked for" '^web$' noweb flow stack plugins api web
sedi 's/^stacks=.*/stacks=web/' .flow/config
expect_in "...by doctor" 'FAIL  flow-web plugin not enabled' noweb flow doctor --quick
echo "web.check=true" >>.flow/config
expect_in "...only a warning when the project gives its own commands" 'warn  no flow-web plugin: verify uses the project' noweb flow doctor --quick

# The contract, with an extension that has only what it needs: a missing verb (exit 2) adds nothing.
mkdir -p "$WORK/extbin"
cat >"$WORK/extbin/flow-ext-mini" <<'SH'
#!/bin/sh
case "$1" in
  tools) echo "  hello [name]   says hello" ;;
  hello) echo "hello ${2:-you} from $(basename "$FLOW_ROOT")" ;;
  version) echo 1.2.3 ;;
  agents) echo "scout haiku" ;;
  ticket) echo "not the core's ticket" ;;
  before-verify) [ -z "$MINI_FAIL" ] || { echo "mini says no"; exit 1; } ;;
  guide) [ -z "$MINI_FAIL" ] || exit 1; exit 2 ;;
  *) echo "mini: unknown verb '$1'" >&2; exit 2 ;;
esac
SH
chmod +x "$WORK/extbin/flow-ext-mini"
old 'type=app\nstacks=x\nx.check=echo stack-ran\nextensions=mini\n'
mini() { env PATH="$WORK/extbin:$PATH" "$@"; }
expect_out "an extension's subagent is in the model list, with its own default" '^scout +haiku \(default\)$' mini flow model
expect_out "...and gets the project's model" '^opus$' mini bash -c 'echo model.scout=opus >>.flow/config; flow model scout; sed "/^model.scout=/d" .flow/config >c && mv c .flow/config'
expect_out "another extension's tool runs as flow <tool>" '^hello Ada from flow$' mini flow hello Ada
expect_not "...never in place of a core tool" "not the core's ticket" mini flow ticket --help
expect_out "verbs it lacks add nothing" '^verify check: OK$' mini flow verify check
expect_rc "...guide" 0 test -z "$(mini flow ext guide plan 2>&1)"
expect_not "...doctor and verify do not show its usage error" 'unknown verb' mini bash -c 'flow doctor --quick; flow verify check'
expect_out "a guide that fails is not passed over" '^flow-ext-mini guide plan failed' mini env MINI_FAIL=1 flow ext guide plan
expect_rc "a failing before-verify fails verify" 1 mini env MINI_FAIL=1 flow verify check
expect_not "...before the stacks run" 'stack-ran' mini env MINI_FAIL=1 flow verify check
expect_out "upgrade pins it" 'min\.flow-mini=1\.2\.3' mini flow upgrade
old 'type=app\nstacks=x\nx.check=true\nextensions=\n'; mkdir -p .claude; echo '{}' >.claude/settings.json
expect_rc "flow ext add with only the verbs it needs" 0 mini flow ext add mini
expect_out "...in .flow/config, pinned" '^extensions=mini min\.flow-mini=1\.2\.3$' bash -c 'grep -E "^(extensions|min.flow-mini)=" .flow/config | paste -sd" " -'
expect_not "...and not enabled as a plugin of this marketplace" 'flow-mini@flowshop' cat .claude/settings.json
rm -rf "$WORK/miniapp"; mkdir -p "$WORK/miniapp" && cd "$WORK/miniapp" && git init -q
out=$(mini flow init app --stack api --ext mini 2>&1)
expect_out "init --ext with it" '^Next steps:$' printf '%s\n' "$out"
expect_out "...says who enables a plugin from elsewhere" 'flow-mini is not in the flowshop marketplace' printf '%s\n' "$out"
expect_not "...not init" 'flow-mini@flowshop' cat .claude/settings.json
cd "$P"

# --------------------------------------------------------------------------------------------------
group "Several stacks per project (dummy stacks)"
mkdir -p "$WORK/stackbin"
for n in alpha beta; do
  cat >"$WORK/stackbin/flow-stack-$n" <<EOF
#!/usr/bin/env bash
case "\$1" in
  rules) echo "# Stack rules (flow-$n)" ;;
  review-paths) echo src; echo $n ;;
  doctor) echo "  ok    $n tools" ;;
  init) echo "  seed   $n.txt"; touch $n.txt ;;
  verify) echo "$n verify \$2"; v=$(echo $n | tr a-z A-Z)_RC; exit "\${!v:-0}" ;;
  hello) echo "hello from $n" ;;
  loop-allow) [[ $n == alpha ]] || exit 1; echo "Bash($n run:*)"; echo "not a rule"; echo "Bash($n run:*)" ;;
  *) exit 1 ;;
esac
EOF
  chmod +x "$WORK/stackbin/flow-stack-$n"
done
export PATH="$WORK/stackbin:$PATH"
M="$WORK/multi"; mkdir -p "$M" && cd "$M" && git init -q
expect_out "init with two stacks" 'seed   beta.txt' flow init game --stack alpha --stack beta
expect_out "config lists both" '^stacks=alpha beta$' cat .flow/config
expect_rc "settings allow both; plugins from elsewhere are not enabled as this marketplace's" 0 python3 -c '
import json; d = json.load(open(".claude/settings.json"))
assert sorted(d["enabledPlugins"]) == ["flow@flowshop"], d["enabledPlugins"]
assert "Bash(flow-stack-beta:*)" in d["permissions"]["allow"]'
expect_out "stack list" 'alpha' flow stack list
expect_out "verify runs every stack in order" 'alpha verify test(.|\n)*beta verify test(.|\n)*verify test: OK' bash -c 'flow verify test | tr "\n" " "'
expect_rc "a failing stack fails verify" 1 env BETA_RC=1 flow verify test
expect_out "the failing stack is named" 'FAILED in stack beta' bash -c 'BETA_RC=1 flow verify test; true'
expect_rc "a stack that cannot run gives 3 after the others ran" 3 env ALPHA_RC=3 flow verify test
expect_out "...and the others still ran" 'beta verify test' bash -c 'ALPHA_RC=3 flow verify test; true'
sedi '/^assets\.catalog=/d' .flow/config
expect_not "no assets.catalog: no catalog" 'Asset catalog' flow verify data
echo "beta.test=echo custom beta test" >>.flow/config
expect_out "a project override replaces a stack's step" 'custom beta test' flow verify test
expect_not "...without calling the stack" 'beta verify test' flow verify test
echo "stacks=alpha gamma" >>.flow/config
expect_rc "a stack without its plugin cannot run" 3 flow verify check
expect_out "...and says which plugin to install" 'flow-gamma plugin is not enabled' bash -c 'flow verify check 2>&1; true'
expect_out "doctor reports a stack with neither a plugin nor commands" 'FAIL  stack gamma has no plugin and no commands' bash -c 'flow stack doctor; true'
echo "gamma.test=echo gamma via the project" >>.flow/config
expect_out "...fine when the project gives its own commands" 'ok    stack gamma: the project.s own commands' bash -c 'flow stack doctor; true'
expect_out "...and verify runs them" 'gamma via the project' bash -c 'flow verify test; true'
sedi '/^gamma\.test=/d' .flow/config
echo "stacks=alpha beta" >>.flow/config
expect_out "rules from every stack" 'flow-alpha(.|\n)*flow-beta' bash -c 'flow stack rules | tr "\n" " "'
expect_out "a stack's own command" 'hello from beta' flow stack beta hello
expect_out "review paths are merged without duplicates" '^1$' bash -c 'bash "$0/scripts/stack.sh" review-paths | grep -c "^src$"' "$FLOW"
expect_out "loop-allow: the commands each stack lets flow loop's sessions run, once each" '^Bash\(alpha run:\*\)$' flow stack loop-allow
expect_out "...only permission rules, without a stack that has no such verb (an older plugin), still exit 0" '^1$' \
  bash -c 'flow stack loop-allow | wc -l | tr -d " "'
expect_out "flow-demo lets them build and test the sim" '^Bash\(dotnet build:\*\) Bash\(dotnet test:\*\)$' \
  bash -c 'flow-stack-demo loop-allow | tr "\n" " " | sed "s/ $//"'
# Long verify output is saved whole and shown shortened (Claude reads every line it is shown).
cat >"$WORK/long-test.sh" <<'LONG'
for i in $(seq 1 300); do
  echo "line $i"
  if [ "$i" = 100 ]; then echo "screenshot: shots/7-panel.png"; fi
  if [ "$i" = 150 ]; then echo "ERROR boom in the middle"; fi
done
exit "${LONG_RC:-0}"
LONG
cp .flow/config "$WORK/multi-config"
echo "beta.test=bash $WORK/long-test.sh" >>.flow/config
expect_out "long output is shortened" 'shortened from 30[0-9] lines, [0-9]+ characters: the full output is in \.ticket-drafts/verify-beta-test\.log' flow verify test
expect_not "...leaving out the middle" '^line 120$' flow verify test
expect_out "...but keeps error lines from the middle" '^ERROR boom in the middle$' flow verify test
expect_out "...screenshot lines" '^screenshot: shots/7-panel\.png$' flow verify test
expect_out "...the end" '^line 300$' flow verify test
expect_out "...and marks the gaps" '\[\.\.\. [0-9]+ lines \.\.\.\]' flow verify test
expect_out "the full log is saved" '^300$' bash -c 'grep -c "^line " .ticket-drafts/verify-beta-test.log'
expect_out "short output is shown as it is" '^alpha verify test$' flow verify test
expect_out "...with no note (only the long one has one)" '^1$' bash -c 'flow verify test | grep -c "shortened from"'
expect_out "FLOW_VERIFY_LINES raises the limit" '^line 120$' env FLOW_VERIFY_LINES=1000 flow verify test
expect_rc "a long failing step still fails verify" 1 env LONG_RC=1 flow verify test
expect_out "...and its stack is named" 'FAILED in stack beta' bash -c 'LONG_RC=1 flow verify test; true'
expect_rc "a long step that cannot run still gives 3" 3 env LONG_RC=3 flow verify test
# Characters count too, not only lines: one huge line, or many long ones, are shortened as well.
cat >"$WORK/wide-test.sh" <<'WIDE'
case "${WIDE:-one}" in
  one) python3 -c 'print("x" * 200000)'; echo "wide done" ;;
  many) for i in $(seq 1 200); do python3 -c 'import sys; print("line %s " % sys.argv[1] + "y" * 3000)' "$i"; done ;;
  progress) python3 -c 'import sys; sys.stdout.write("".join("\rtest %d/5000" % i for i in range(1, 5001)) + "\n")'
    for i in $(seq 1 3); do printf 'crlf line %s\r\n' "$i"; done ;;
  zeros) for i in $(seq 1 300); do
      if [ "$i" -le 100 ]; then echo "Errors: 0, Failed: 0 in batch $i"; else echo "line $i"; fi
      if [ "$i" = 150 ]; then echo "error CS1002: ; expected"; fi
    done ;;
esac
WIDE
cp "$WORK/multi-config" .flow/config
echo "beta.test=bash $WORK/wide-test.sh" >>.flow/config
out=$(flow verify test)
expect_rc "one 200,000-character line is shortened (it was shown whole)" 0 test "${#out}" -lt 14000
expect_out "...cut, saying how much was left out" '\[\.\.\. 199700 more characters\]' printf '%s\n' "$out"
expect_out "...with the note and the full log" 'shortened from [0-9] lines, 20[0-9]{4} characters: the full output is in \.ticket-drafts/verify-beta-test\.log' printf '%s\n' "$out"
expect_out "...and the full log keeps it" '^1$' awk 'length($0) == 200000 { n++ } END { print n + 0 }' .ticket-drafts/verify-beta-test.log
out=$(WIDE=many flow verify test)
expect_rc "200 lines of 3,000 characters stay within FLOW_VERIFY_CHARS (they were 120,000 after shortening)" 0 test "${#out}" -lt 14000
expect_out "...keeping the start and the end" '^line 200 y+ \[\.\.\. 2709 more characters\]$' printf '%s\n' "$out"
expect_out "...and saying how many kept lines are left out" '\[\.\.\. [0-9]+ more kept lines \.\.\.\]' printf '%s\n' "$out"
out=$(WIDE=progress flow verify test)
expect_out "a progress line rewritten with \\r shows its last state" '^test 5000/5000$' printf '%s\n' "$out"
expect_out "...and lines ending in \\r\\n stay whole" '^crlf line 3$' printf '%s\n' "$out"
out=$(WIDE=zeros flow verify test)
expect_out "error lines that count none do not crowd out a real error" '^error CS1002: ; expected$' printf '%s\n' "$out"
expect_not "...and are not kept" '^Errors: 0, Failed: 0' printf '%s\n' "$out"
cp "$WORK/multi-config" .flow/config
cd "$P"

# --------------------------------------------------------------------------------------------------
group "Stale ticket branches: flow ticket branch merges the default branch in (#34)"
# A stack that generates gen/out.txt from src/in.txt (one line, so any two changes to the source conflict there);
# DELTA_REGEN_FAIL=1 makes generating fail; DELTA_REGEN_SIDE=1 makes it change side.txt too (outside its generated
# paths, as a scene build changes materials). Its generated list has lines that are not paths inside the project.
cat >"$WORK/stackbin/flow-stack-delta" <<'EOF'
#!/usr/bin/env bash
case "$1" in
  rules) echo "# Stack rules (flow-delta)" ;;
  init|doctor) ;;
  generated) echo gen; echo "not a path!"; echo ../outside; echo . ;;
  regen) if [[ -n ${DELTA_REGEN_FAIL:-} ]]; then echo "delta: src/in.txt does not parse" >&2; exit 1; fi
    if [[ -n ${FLOW_REGEN_FILES:-} ]]; then printf '%s\n' "$FLOW_REGEN_FILES" >"$WORK/delta-regen-files"; fi
    if [[ -n ${DELTA_REGEN_SIDE:-} ]]; then echo "side $(wc -l <src/in.txt | tr -d ' ')" >side.txt; fi
    mkdir -p gen && tr a-z A-Z <src/in.txt | tr '\n' ' ' >gen/out.txt ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$WORK/stackbin/flow-stack-delta"
export FAKE_GH_STATE="$WORK/gh-stale.json"
SB="$WORK/stale"; mkdir -p "$SB" && cd "$SB" && git init -q
git init -q --bare "$WORK/stale-origin.git" && git remote add origin "$WORK/stale-origin.git"
flow init game --stack alpha --stack delta >/dev/null 2>&1
flow ticket init >/dev/null 2>&1
mkdir -p src shared-specs
printf 'alpha\none\ntwo\nthree\n' >src/in.txt
printf '# Architecture\n\n## Economy\n\ncoins\n\n## Combat\n\nswords\n' >shared-specs/ARCHITECTURE.md
printf 'x = 1\n' >logic.txt && printf 'old\n' >old.txt
flow stack regen && git add -A && git commit -qm "Start" && git push -q -u origin main
expect_out "flow stack generated: the files the stacks generate" '^gen$' flow stack generated
expect_out "...only path-like lines inside the project; a stack without the verb (an older plugin) adds none" '^1$' \
  bash -c 'flow stack generated | wc -l | tr -d " "'
expect_out "flow stack regen generates them again" '^ALPHA ONE TWO THREE $' cat gen/out.txt
mainchange() { git switch -q main && "$@" && flow stack regen && git add -A && git commit -qm "Another ticket merged" && git push -q; }
# A clean merge
t1=$(newnum "Clean merge")
flow ticket branch "$t1" >/dev/null && echo "ticket one" >one.txt && git add one.txt && git commit -qm "Ticket one's spec"
mainchange sh -c 'echo two >two.txt'
expect_out "a ticket branch the default branch moved past: it is merged in" \
  "^#$t1: merged main into story/$t1-clean-merge \(1 commit\(s\) merged since the branch was made\)$" flow ticket branch "$t1"
expect_rc "...so the ticket builds on the other ticket's change" 0 test -f two.txt
expect_rc "...and keeps its own" 0 test -f one.txt
expect_not "...and a rerun (spec, then implement) has nothing left to merge" 'merged|commit\(s\)' flow ticket branch "$t1"
# Only generated files conflict: the default branch's are taken and generated again from the merged sources.
git switch -q main
t2=$(newnum "Generated only")
flow ticket branch "$t2" >/dev/null && sed 's/^alpha$/alpha-ticket/' src/in.txt >src/in.tmp && mv src/in.tmp src/in.txt &&
  flow stack regen && git commit -qam "Ticket two's data"
mainchange sh -c 'echo gamma >>src/in.txt'
out=$(flow ticket branch "$t2" 2>&1); rc=$?
expect_out "a merge that conflicts only in generated files takes the default branch's and generates them again" \
  "^#$t2: merged main into story/$t2-generated-only \(1 commit\(s\)\); it conflicted only in generated files \(gen/out\.txt\): took main's and generated them again \(flow stack regen\)$" \
  printf '%s\n' "$out"
expect_rc "...exit 0" 0 test "$rc" = 0
expect_out "...from both sides' sources" '^ALPHA-TICKET ONE TWO THREE GAMMA $' cat gen/out.txt
expect_rc "...committed as the merge" 0 git rev-parse -q --verify HEAD^2
expect_out "...with nothing left over" '^$' bash -c 'git status --porcelain; echo'
# Generating them again fails: the merge is undone.
git switch -q main
t3=$(newnum "Generator broken")
flow ticket branch "$t3" >/dev/null && sed 's/^one$/one-ticket/' src/in.txt >src/in.tmp && mv src/in.tmp src/in.txt &&
  flow stack regen && git commit -qam "Ticket three's data"
mainchange sh -c 'echo delta >>src/in.txt'
git switch -q "story/$t3-generator-broken" && before=$(git rev-parse HEAD)
out=$(DELTA_REGEN_FAIL=1 flow ticket branch "$t3" 2>&1); rc=$?
expect_rc "generating them again fails: exit 3" 0 test "$rc" = 3
expect_out "...saying the merge was undone" "^#$t3: merging main into story/$t3-generator-broken conflicted only in generated files \(gen/out\.txt\), but generating them again failed, so the merge was undone" \
  printf '%s\n' "$out"
expect_out "...with what the generator said" '^  delta: src/in\.txt does not parse$' printf '%s\n' "$out"
expect_rc "...the branch is as it was" 0 test "$(git rev-parse HEAD)" = "$before"
expect_rc "...no merge in progress" 1 git rev-parse -q --verify MERGE_HEAD
expect_out "...and nothing left over" '^$' bash -c 'git status --porcelain; echo'
expect_out "...once it works again, a rerun merges" "^#$t3: merged main into story/$t3-generator-broken .*generated them again" flow ticket branch "$t3"
# Any other conflict: the merge is undone, naming the files and where they conflict.
git switch -q main
t4=$(newnum "Both changed the docs")
flow ticket branch "$t4" >/dev/null &&
  sed 's/^coins$/coins and gems/' shared-specs/ARCHITECTURE.md >a.tmp && mv a.tmp shared-specs/ARCHITECTURE.md &&
  echo 'x = 2' >logic.txt && git rm -q old.txt && sed 's/^two$/two-ticket/' src/in.txt >src/in.tmp && mv src/in.tmp src/in.txt &&
  flow stack regen && git add -A && git commit -qm "Ticket four's spec"
mainchange sh -c 'sed "s/^coins$/coins, spent in the shop/" shared-specs/ARCHITECTURE.md >a.tmp && mv a.tmp shared-specs/ARCHITECTURE.md &&
  echo "x = 3" >logic.txt && echo changed >>old.txt && echo epsilon >>src/in.txt'
git switch -q "story/$t4-both-changed-the-docs" && before=$(git rev-parse HEAD)
out=$(flow ticket branch "$t4" 2>&1); rc=$?
expect_rc "a conflict outside generated files: exit 3" 0 test "$rc" = 3
expect_out "...naming what conflicts" "^#$t4: merging main \(1 commit\(s\) merged since the branch was made\) into story/$t4-both-changed-the-docs conflicts:$" \
  printf '%s\n' "$out"
expect_out "...a Markdown file: under which heading" '^  shared-specs/ARCHITECTURE\.md \(1 conflicting part: under "## Economy"\)$' printf '%s\n' "$out"
expect_out "...another file: how many parts" '^  logic\.txt \(1 conflicting part\)$' printf '%s\n' "$out"
expect_out "...a file deleted on one side" '^  old\.txt \(deleted on one side, changed on the other\)$' printf '%s\n' "$out"
expect_out "...generated files only counted (regen makes them)" '^  \(and generated files, which flow stack regen makes again: 1\)$' printf '%s\n' "$out"
expect_out "...and how to resolve it" '^The merge was undone: the branch is as it was\. Resolve it by hand: git merge main, fix those parts' printf '%s\n' "$out"
expect_rc "...the branch is as it was" 0 test "$(git rev-parse HEAD)" = "$before"
expect_rc "...no merge in progress" 1 git rev-parse -q --verify MERGE_HEAD
expect_out "...and nothing left over" '^$' bash -c 'git status --porcelain; echo'
# Docs under shared-specs/ where both sides only added text (two specs each adding a section at the end): both
# are kept, the default branch's first (#49); here with a generated file too.
t5=$(newnum "Second spec section")
flow ticket branch "$t5" >/dev/null && printf '\n## Go A (#%s)\n\nport A\n' "$t5" >>shared-specs/ARCHITECTURE.md &&
  sed 's/^three$/three-ticket/' src/in.txt >src/in.tmp && mv src/in.tmp src/in.txt && flow stack regen && git commit -qam "Ticket five's spec"
mainchange sh -c 'printf "\n## Go B (#90)\n\nport B\n" >>shared-specs/ARCHITECTURE.md && echo zeta >>src/in.txt'
out=$(flow ticket branch "$t5" 2>&1); rc=$?
expect_out "docs where both sides only added text: both kept, the default branch's first (#49)" \
  "^#$t5: merged main into story/$t5-second-spec-section \(1 commit\(s\)\); both sides only added text in shared-specs/ARCHITECTURE\.md \(1 conflicting part: under \"## Combat\"\): kept both, main's first; generated files \(gen/out\.txt\): took main's and generated them again \(flow stack regen\)$" \
  printf '%s\n' "$out"
expect_rc "...exit 0" 0 test "$rc" = 0
expect_rc "...main's section, then the ticket's" 0 awk '/^## Go B/ { b = NR } /^## Go A/ { a = NR } END { exit !(b && a && b < a) }' shared-specs/ARCHITECTURE.md
expect_not "...no conflict markers left" '^(<<<<<<<|=======|>>>>>>>|\|\|\|\|\|\|\|)' cat shared-specs/ARCHITECTURE.md
expect_out "...the rest of the file as both had it" '^coins, spent in the shop$' cat shared-specs/ARCHITECTURE.md
expect_out "...the generated file from both sources" '^ALPHA ONE TWO THREE-TICKET GAMMA DELTA EPSILON ZETA $' cat gen/out.txt
expect_rc "...committed as the merge" 0 git rev-parse -q --verify HEAD^2
expect_out "...with nothing left over" '^$' bash -c 'git status --porcelain; echo'
expect_out "...and noted on the ticket" 'both sides only added text in shared-specs/ARCHITECTURE\.md .*so both were kept, main.s \(merged earlier\) first' \
  flow ticket show "$t5"
# A line both sides changed, a doc outside shared-specs/, or code: still the dev's; a doc that would merge is marked.
mainchange sh -c 'printf "# Notes\n\nfirst\n" >notes.md'
t6=$(newnum "Docs and code")
flow ticket branch "$t6" >/dev/null && printf '\n## Go C (#%s)\n\nport C\n' "$t6" >>shared-specs/ARCHITECTURE.md &&
  echo "branch note" >>notes.md && echo 'x = 4' >logic.txt && git commit -qam "Ticket six's spec"
mainchange sh -c 'printf "\n## Go D (#91)\n\nport D\n" >>shared-specs/ARCHITECTURE.md && echo "main note" >>notes.md && echo "x = 5" >logic.txt'
git switch -q "story/$t6-docs-and-code" && before=$(git rev-parse HEAD)
out=$(flow ticket branch "$t6" 2>&1); rc=$?
expect_rc "a code conflict still undoes the merge (exit 3)" 0 test "$rc" = 3
expect_out "...naming it" '^  logic\.txt \(1 conflicting part\)$' printf '%s\n' "$out"
expect_out "...a doc outside shared-specs/ is not merged by itself" '^  notes\.md \(1 conflicting part: under "# Notes"\)$' printf '%s\n' "$out"
expect_out "...a shared-specs doc where both sides only added text is marked" \
  '^  shared-specs/ARCHITECTURE\.md \(1 conflicting part: under "## Go B \(#90\)"\): both sides only added text, keep both$' printf '%s\n' "$out"
expect_rc "...the branch is as it was" 0 test "$(git rev-parse HEAD)" = "$before"
expect_rc "...no merge in progress" 1 git rev-parse -q --verify MERGE_HEAD
# Only a doc conflicts, but on a line both sides changed: never both versions kept without a word.
git switch -q main
t7=$(newnum "Same line")
flow ticket branch "$t7" >/dev/null && sed 's/^swords$/swords and bows/' shared-specs/ARCHITECTURE.md >a.tmp &&
  mv a.tmp shared-specs/ARCHITECTURE.md && git commit -qam "Ticket seven's spec"
mainchange sh -c 'sed "s/^swords$/swords and shields/" shared-specs/ARCHITECTURE.md >a.tmp && mv a.tmp shared-specs/ARCHITECTURE.md'
out=$(flow ticket branch "$t7" 2>&1); rc=$?
expect_rc "a line both sides changed in a shared-specs doc still blocks (exit 3)" 0 test "$rc" = 3
expect_out "...listed as the dev's" '^  shared-specs/ARCHITECTURE\.md \(1 conflicting part: under "## Combat"\)$' printf '%s\n' "$out"
expect_rc "...no merge in progress" 1 git rev-parse -q --verify MERGE_HEAD
# ...also a line that looks like a conflict marker (a heading's ======= underline), which both sides changed.
mainchange sh -c 'printf "Guide\n=======\n\nbody\n" >shared-specs/GUIDE.md'
t8=$(newnum "Underline")
flow ticket branch "$t8" >/dev/null && sed 's/^=======$/=====/' shared-specs/GUIDE.md >g.tmp && mv g.tmp shared-specs/GUIDE.md &&
  git commit -qam "Ticket eight's spec"
mainchange sh -c 'sed "s/^=======$/========/" shared-specs/GUIDE.md >g.tmp && mv g.tmp shared-specs/GUIDE.md'
out=$(flow ticket branch "$t8" 2>&1); rc=$?
expect_rc "a changed ======= line (a heading's underline) is not taken for a conflict marker (exit 3)" 0 test "$rc" = 3
expect_out "...listed as the dev's" '^  shared-specs/GUIDE\.md \(1 conflicting part\)$' printf '%s\n' "$out"
expect_rc "...no merge in progress" 1 git rev-parse -q --verify MERGE_HEAD
# Docs where both sides only added text and generated files, but generating them again fails: the merge is undone.
git switch -q main
t9=$(newnum "Docs and a broken generator")
flow ticket branch "$t9" >/dev/null && printf '\n## Go E (#%s)\n\nport E\n' "$t9" >>shared-specs/ARCHITECTURE.md &&
  sed 's/^two$/two-nine/' src/in.txt >src/in.tmp && mv src/in.tmp src/in.txt && flow stack regen && git commit -qam "Ticket nine's spec"
mainchange sh -c 'printf "\n## Go F (#92)\n\nport F\n" >>shared-specs/ARCHITECTURE.md && echo eta >>src/in.txt'
git switch -q "story/$t9-docs-and-a-broken-generator" && before=$(git rev-parse HEAD)
out=$(DELTA_REGEN_FAIL=1 flow ticket branch "$t9" 2>&1); rc=$?
expect_rc "docs that would merge, but generating the generated files again fails: exit 3" 0 test "$rc" = 3
expect_out "...naming both" "^#$t9: merging main into story/$t9-docs-and-a-broken-generator conflicted only in generated files \(gen/out\.txt\) and in docs where both sides only added text \(shared-specs/ARCHITECTURE\.md \(1 conflicting part: under \"## Go D \(#91\)\"\)\), but generating them again failed, so the merge was undone" \
  printf '%s\n' "$out"
expect_rc "...the branch is as it was" 0 test "$(git rev-parse HEAD)" = "$before"
expect_rc "...no merge in progress" 1 git rev-parse -q --verify MERGE_HEAD
expect_out "...and nothing left over" '^$' bash -c 'git status --porcelain; echo'
# Both sides added the same heading: kept both, the doc would say two things about one subject, so it stays the dev's.
git switch -q main
t10=$(newnum "Same heading")
flow ticket branch "$t10" >/dev/null && printf '\n## Save format\n\nJSON, one file per slot\n' >>shared-specs/ARCHITECTURE.md &&
  git commit -qam "Ticket ten's spec"
mainchange sh -c 'printf "\n## Save format\n\nbinary, one file\n" >>shared-specs/ARCHITECTURE.md'
out=$(flow ticket branch "$t10" 2>&1); rc=$?
expect_rc "both sides added the same heading to a shared-specs doc: still the dev's (exit 3)" 0 test "$rc" = 3
expect_out "...saying which heading" \
  '^  shared-specs/ARCHITECTURE\.md \(1 conflicting part: under "## Save format"\): both sides added the heading "## Save format", which would then be in it twice$' \
  printf '%s\n' "$out"
expect_rc "...no merge in progress" 1 git rev-parse -q --verify MERGE_HEAD
# The same subheading under each side's own section (### Tests), and a "# comment" in a code block: no heading added
# twice, so it merges.
git switch -q main
t11=$(newnum "Own sections")
flow ticket branch "$t11" >/dev/null &&
  printf '\n## Go G (#%s)\n\n### Tests\n\n```sh\n# run it\n```\n' "$t11" >>shared-specs/ARCHITECTURE.md && git commit -qam "Ticket eleven's spec"
mainchange sh -c 'printf "\n## Go H (#93)\n\n### Tests\n\n\`\`\`sh\n# run it\n\`\`\`\n" >>shared-specs/ARCHITECTURE.md'
out=$(flow ticket branch "$t11" 2>&1); rc=$?
expect_out "the same subheading under each side's own section, and a # comment in code, still merge" \
  "^#$t11: merged main into story/$t11-own-sections \(1 commit\(s\)\); both sides only added text in shared-specs/ARCHITECTURE\.md" \
  printf '%s\n' "$out"
expect_rc "...exit 0" 0 test "$rc" = 0
expect_rc "...both sections there, main's first" 0 awk '/^## Go H/ { h = NR } /^## Go G/ { g = NR } END { exit !(h && g && h < g) }' shared-specs/ARCHITECTURE.md
# What generating them again changed outside the generated paths goes into the merge too (a scene build's
# materials); the stacks are told which files conflicted; untracked files there before stay out of it (#53).
git switch -q main
echo "side 0" >side.txt && git add side.txt && git commit -qm "Side file" && git push -q
t12=$(newnum "Generated and side")
flow ticket branch "$t12" >/dev/null && sed 's/^three$/three-ticket/' src/in.txt >src/in.tmp && mv src/in.tmp src/in.txt &&
  flow stack regen && git commit -qam "Ticket twelve's data"
mainchange sh -c 'echo zeta >>src/in.txt'
git switch -q "story/$t12-generated-and-side" && echo junk >gen/junk.txt && rm -f "$WORK/delta-regen-files"
out=$(DELTA_REGEN_SIDE=1 flow ticket branch "$t12" 2>&1); rc=$?
expect_out "a merge with generated conflicts tells the stacks which files conflicted (FLOW_REGEN_FILES)" '^gen/out\.txt$' \
  cat "$WORK/delta-regen-files"
expect_out "...merges" "^#$t12: merged main into story/$t12-generated-and-side .*generated them again" printf '%s\n' "$out"
expect_out "...with what generating changed in a tracked file outside the generated paths" '^side [1-9][0-9]*$' git show HEAD:side.txt
expect_rc "...in the merge commit" 0 git rev-parse -q --verify HEAD^2
expect_out "...leaving only the untracked file that was there before" '^\?\? gen/junk\.txt$' git status --porcelain
expect_rc "...which stays out of the merge" 0 bash -c '! git cat-file -e HEAD:gen/junk.txt 2>/dev/null'
rm -f gen/junk.txt
# The project's own generated files (generated= in .flow/config), e.g. assets its scene build writes (#53).
git switch -q main
mkdir -p proj && echo "made 0" >proj/made.txt &&
  printf 'generated=proj\ngenerated=../outside\ngenerated=has space\n' >>.flow/config && git add -A && git commit -qm "Project generated" && git push -q
expect_out "flow stack generated adds the project's generated= lines" '^proj$' flow stack generated
expect_out "...only path-like ones inside the project" '^2$' bash -c 'flow stack generated | wc -l | tr -d " "'
t13=$(newnum "Project generated")
flow ticket branch "$t13" >/dev/null && echo "made ticket" >proj/made.txt && git commit -qam "Ticket thirteen's build"
mainchange sh -c 'echo "made main" >proj/made.txt'
out=$(flow ticket branch "$t13" 2>&1); rc=$?
expect_out "a conflict there takes the default branch's and generates again" \
  "^#$t13: merged main into story/$t13-project-generated .*conflicted only in generated files \(proj/made\.txt\)" printf '%s\n' "$out"
expect_rc "...exit 0" 0 test "$rc" = 0
expect_out "...main's" '^made main$' cat proj/made.txt
git switch -q main
# Uncommitted changes: nothing is merged; it says what to merge.
mainchange sh -c 'echo more >>two.txt'
git switch -q "story/$t1-clean-merge" && echo wip >>one.txt
out=$(flow ticket branch "$t1" 2>&1); rc=$?
expect_out "with uncommitted changes nothing is merged: it says what to merge once they are committed" \
  "^#$t1: main has [0-9]+ commit\(s\) this branch does not have \(merged since it was made\)\. Commit this ticket's changes, then bring them in: git merge main$" \
  printf '%s\n' "$out"
expect_rc "...exit 0" 0 test "$rc" = 0
expect_rc "...the changes untouched" 0 grep -q wip one.txt
git checkout -q -- one.txt
# The branch's newer commits on origin (pushed from another checkout) come first, so a git pull after still works.
flow ticket push >/dev/null 2>&1
git clone -q "$WORK/stale-origin.git" "$WORK/stale-other"
(cd "$WORK/stale-other" && git switch -q "story/$t1-clean-merge" && echo other >other.txt && git add other.txt &&
  git commit -qm "From the other checkout" && git push -q)
git fetch -q origin
out=$(flow ticket branch "$t1" 2>&1)
expect_out "the branch's own newer commits on origin are brought in first" "^#$t1: brought in origin/story/$t1-clean-merge's newer commits$" printf '%s\n' "$out"
expect_out "...then the default branch" "^#$t1: merged main into story/$t1-clean-merge" printf '%s\n' "$out"
expect_rc "...so git pull has nothing to reconcile" 0 git pull -q
expect_rc "...and it has both" 0 test -f other.txt -a "$(tail -n1 two.txt)" = more
# flow ticket depends: a dependency the spec found goes on the ticket's Depends on: line (#49).
expect_out "flow ticket depends adds a dependency" "^#$t2: depends on #$t1 \(added #$t1\): flow loop and flow ticket next wait until they are merged$" \
  flow ticket depends "$t2" "$t1"
expect_out "...on the issue's Depends on: line" "^Depends on: #$t1$" gh issue view "$t2" --json body --jq .body
expect_out "...more of them, keeping the ones it had" "^#$t2: depends on #$t1, #$t3 \(added #$t3\)" flow ticket depends "$t2" "$t1" "$t3"
expect_out "...once each" "^#$t2: depends on #$t1, #$t3 already \(nothing changed\)$" flow ticket depends "$t2" "$t3"
expect_out "...shown by flow ticket list" "^#$t2 .* $t1,$t3 " flow ticket list
expect_rc "a ticket cannot depend on itself" 1 flow ticket depends "$t2" "$t2"
expect_in "...nor on one that depends on it" "#$t1 cannot depend on #$t2: #$t2 depends on #$t1 already" flow ticket depends "$t1" "$t2"
flow ticket depends "$t4" "$t2" >/dev/null
expect_in "...even through another" "#$t1 cannot depend on #$t4: #$t4 depends on #$t1 already" flow ticket depends "$t1" "$t4"
expect_rc "...which changes nothing" 1 bash -c 'gh issue view "$1" --json body --jq .body | grep -q "^Depends on: #"' _ "$t1"
expect_in "...nor on a ticket that does not exist" '^There is no ticket #999\.$' flow ticket depends "$t1" 999
nodeps=$(gh issue create --title "Written elsewhere" --body "## Goal
Something." | sed 's|.*/||')
expect_out "a body without a Depends on: line gets one at the top" "^Depends on: #$t1$" \
  bash -c 'flow ticket depends "$1" "$2" >/dev/null && gh issue view "$1" --json body --jq .body | head -n 1' _ "$nodeps" "$t1"
expect_out "...above the rest" '^## Goal$' gh issue view "$nodeps" --json body --jq .body
expect_in "a ticket that does not exist depends on nothing" '^There is no ticket #999\.$' flow ticket depends 999 "$t1"
noted=$(gh issue create --title "Noted deps" --body 'Depends on: #'"$t1"' (the save system, see docs\notes)

## Goal
Something.' | sed 's|.*/||')
expect_out "what the lead wrote on the Depends on: line stays, the new ones at the end" \
  "^#$noted: depends on #$t1, #$t3 \(added #$t3\)" flow ticket depends "$noted" "$t3"
expect_out "...on the issue" "^Depends on: #$t1 \(the save system, see docs\\\\notes\), #$t3$" gh issue view "$noted" --json body --jq .body
expect_out "...read by flow ticket list" "^#$noted .* $t1,$t3 " flow ticket list
expect_out "...noted on the ticket, with how to undo it" "Depends on: added #$t3 \(flow ticket depends\).*flow ticket depends $noted --drop $t3" \
  flow ticket show "$noted"
expect_out "flow ticket depends --drop takes one off the line" "^#$noted: depends on #$t1 \(dropped #$t3\)$" flow ticket depends "$noted" --drop "$t3"
expect_out "...keeping the others with what the lead wrote" "^Depends on: #$t1 \(the save system, see docs\\\\notes\)$" \
  gh issue view "$noted" --json body --jq .body
expect_out "...noted on the ticket" "Depends on: dropped #$t3 " flow ticket show "$noted"
expect_out "...one it does not have changes nothing" "^#$noted: does not depend on #$t3 \(nothing changed\)$" flow ticket depends "$noted" --drop "$t3"
expect_out "...without the last one the line says none" "^Depends on: -$" \
  bash -c 'flow ticket depends "$1" --drop "$2" >/dev/null && gh issue view "$1" --json body --jq .body | head -n 1' _ "$noted" "$t1"
expect_in "...any other option is refused" "unknown option '--bogus'" flow ticket depends "$noted" --bogus "$t1"
cd "$P"
export FAKE_GH_STATE="$WORK/gh.json"

# --------------------------------------------------------------------------------------------------
group "Project guard (core)"
GP="$WORK/guarded"; mkdir -p "$GP/.flow" && printf 'type=game\nguard=make release\nguard=scripts/release.sh\n' >"$GP/.flow/config"
ghook() { printf '{"tool_name":"Bash","tool_input":{"command":"%s"}}' "$1" | CLAUDE_PROJECT_DIR="$GP" bash "$FLOW/scripts/guard.sh"; }
expect_rc "blocks a guarded make target" 2 ghook "make release VERSION=1.2.0"
expect_rc "blocks a guarded script, however it is called" 2 ghook "cd x && FOO=1 bash ./scripts/release.sh minor"
expect_in "tells Claude not to work around it" 'Do not retry, rephrase or work around' ghook "make release"
expect_rc "allows other targets" 0 ghook "make release-notes-preview"
expect_rc "allows everything without guard lines" 0 env CLAUDE_PROJECT_DIR="$WORK" bash "$FLOW/scripts/guard.sh" <<<'{"tool_name":"Bash","tool_input":{"command":"make release"}}'
mkdir -p "$WORK/nopy"
for t in bash cat grep dirname sed tr; do ln -sf "$(command -v $t)" "$WORK/nopy/$t"; done
expect_rc "without python3 it fails closed for guarded commands" 2 env PATH="$WORK/nopy" CLAUDE_PROJECT_DIR="$GP" bash "$FLOW/scripts/guard.sh" <<<'{"tool_name":"Bash","tool_input":{"command":"make release"}}'
expect_rc "...and lets the rest run" 0 env PATH="$WORK/nopy" CLAUDE_PROJECT_DIR="$GP" bash "$FLOW/scripts/guard.sh" <<<'{"tool_name":"Bash","tool_input":{"command":"ls"}}'
# Guards match the commands being run, by their project-relative paths (#5).
printf 'guard=scripts/store-publish.mjs\nguard=node scripts/datasafety-publish.mjs\n' >>"$GP/.flow/config"
mkdir -p "$GP/scripts" "$GP/sub" && touch "$GP/scripts/store-publish.mjs" "$GP/scripts/datasafety-publish.mjs"
gblock() { expect_rc "guard blocks: $1" 2 python3 -I "$FLOW/scripts/guard.py" --check "$1" --cwd "${2:-$GP}"; }
gallow() { expect_rc "guard allows: $1" 0 python3 -I "$FLOW/scripts/guard.py" --check "$1" --cwd "${2:-$GP}"; }
gblock "node $GP/scripts/store-publish.mjs"
gblock "node $GP/scripts/datasafety-publish.mjs --dry-run"
gblock "./scripts/datasafety-publish.mjs"
gblock 'node "$PWD/scripts/store-publish.mjs"'
gblock 'node "$(pwd)/scripts/store-publish.mjs"'
gblock "node ../scripts/store-publish.mjs" "$GP/sub"
gblock "cd scripts && node store-publish.mjs"
gblock "npx -y tsx scripts/store-publish.mjs"
gblock "node -r dotenv/config scripts/store-publish.mjs"
gblock "FOO=1 timeout 60 node scripts/store-publish.mjs"
gblock 'echo "$(node scripts/store-publish.mjs)"'
gblock 'echo "`scripts/store-publish.mjs`"'
gblock "$(printf 'cat <<EOF\n$(scripts/store-publish.mjs)\nEOF')"
gblock "echo \$'it\\'s'; scripts/store-publish.mjs"
gallow "git add scripts/datasafety-publish.mjs scripts/store-publish.mjs"
gallow 'git commit -m "Guard scripts/store-publish.mjs"'
gallow "git commit -m 'Run \`scripts/store-publish.mjs\` by hand'"
gallow "$(printf 'git add scripts/store-publish.mjs && git commit -m "$(cat <<'"'"'EOF'"'"'\nDon'"'"'t run scripts/store-publish.mjs from Claude\nnode scripts/store-publish.mjs "now"\nEOF\n)"')"
gallow "$(printf 'flow ticket log 3 --file - <<'"'"'EOF'"'"'\nscripts/store-publish.mjs\nit'"'"'s done\nEOF')"
gallow 'flow ticket log 3 "ran node scripts/store-publish.mjs"'
gallow "grep -n x scripts/store-publish.mjs"
gallow "node scripts/other.mjs scripts/store-publish.mjs"
gallow "echo make release"
# ...and still everything the line runs: no gap the old prefix match did not have.
gblock "make VERSION=1.2.0 release"
gblock "$(printf 'bash <<EOF\nmake release\nEOF')"
gblock "$(printf 'cat <<'"'"'EOF'"'"' | bash\nscripts/release.sh minor\nEOF')"
gblock "$(printf 'ssh build-host <<EOF\nmake release\nEOF')"
gblock 'bash <<< "make release"'
gblock "if true; then make release; fi"
gblock "{ make release; }"
gblock "make -j4 release"
gblock "sh -x scripts/release.sh"
gallow "$(printf 'cat <<EOF >notes.md\nmake release\nEOF')"
gallow "make clean release-notes"
expect_rc "hook: a relative path from the shell's own folder" 2 bash -c 'python3 -c "import json,sys; print(json.dumps({\"tool_name\": \"Bash\", \"cwd\": sys.argv[1], \"tool_input\": {\"command\": \"node store-publish.mjs\"}}))" "$1/scripts" | CLAUDE_PROJECT_DIR="$1" bash "$2"' _ "$GP" "$FLOW/scripts/guard.sh"

# --------------------------------------------------------------------------------------------------
group "One ticket per session (core hook)"
OT="$WORK/oneticket"; mkdir -p "$OT/.flow" && printf 'type=game\n' >"$OT/.flow/config"
expect_out "the core hooks run it on Bash" 'one-ticket\.sh' cat "$FLOW/hooks/hooks.json"
# otx <file> <context tokens> [ticket of an earlier /flow:implement] [ticket of an earlier flow ticket claim]
otx() { python3 -I - "$@" <<'PY'
import json, sys
path, ctx, a = sys.argv[1], int(sys.argv[2]), sys.argv[3:]
rows = []
if len(a) > 0 and a[0]:
    rows.append({"type": "user", "message": {"content": f"<command-name>/flow:implement</command-name> <command-args>{a[0]}</command-args>"}})
content = [{"type": "text", "text": "x"}]
if len(a) > 1:
    content.append({"type": "tool_use", "id": "t1", "name": "Bash", "input": {"command": f"flow ticket claim {a[1]}"}})
rows.append({"type": "assistant", "message": {"model": "claude-opus-5-5", "content": content,
    "usage": {"input_tokens": 5, "cache_read_input_tokens": ctx - 5, "cache_creation_input_tokens": 0}}})
# a subagent's response in the session file (older Claude Code) is not the session's context
rows.append({"type": "assistant", "isSidechain": True, "message": {"model": "claude-opus-5-5", "content": content,
    "usage": {"input_tokens": 5, "cache_read_input_tokens": 1000, "cache_creation_input_tokens": 0}}})
open(path, "w").write("".join(json.dumps(r) + "\n" for r in rows))
PY
}
otjson() { python3 -I -c 'import json, sys; print(json.dumps({"session_id": sys.argv[1], "transcript_path": sys.argv[2], "tool_name": "Bash", "tool_input": {"command": sys.argv[3]}, **(json.loads(sys.argv[4]) if len(sys.argv) > 4 else {})}))' "$@"; }
othook() { otjson "$@" | CLAUDE_PROJECT_DIR="$OT" bash "$FLOW/scripts/one-ticket.sh"; }  # <session> <transcript> <command> [JSON]
otx "$WORK/ot-big.jsonl" 480000 41
expect_rc "a session that worked on another ticket and carries a big context is stopped when it claims the next" 2 \
  othook s1 "$WORK/ot-big.jsonl" "flow ticket claim 42"
expect_in "...saying what it carries" 'already worked on #41 and carries ~480k tokens' othook s2 "$WORK/ot-big.jsonl" "flow ticket claim 42"
expect_in "...to record first what later tickets need" 'flow ticket decide <ticket>' othook s3 "$WORK/ot-big.jsonl" "flow ticket claim 42"
expect_in "...and to offer the lead /clear" 'run /clear, then /flow:implement 42 in the fresh session' othook s4 "$WORK/ot-big.jsonl" "flow ticket claim 42"
expect_rc "...once: when the lead says to go on here, the same command runs" 0 othook s1 "$WORK/ot-big.jsonl" "flow ticket claim 42"
expect_rc "...and so does that ticket's branch" 0 othook s1 "$WORK/ot-big.jsonl" "flow ticket branch 42"
expect_rc "...but another session is stopped (each session once)" 2 othook s5 "$WORK/ot-big.jsonl" "flow ticket claim 42"
expect_rc "the same ticket again (its spec, then its implementation) is not stopped" 0 othook s6 "$WORK/ot-big.jsonl" "flow ticket branch 41"
expect_in "a branch names both commands" '/flow:spec 43 or /flow:implement 43' othook s7 "$WORK/ot-big.jsonl" "flow ticket branch 43"
expect_rc "a subagent is not stopped (its context is its own)" 0 \
  othook s8 "$WORK/ot-big.jsonl" "flow ticket claim 44" '{"agent_id": "a1", "agent_type": "general-purpose"}'
otx "$WORK/ot-claimed.jsonl" 480000 "" 41
expect_in "a ticket claimed without a flow command counts as worked on" 'already worked on #41 ' othook s9 "$WORK/ot-claimed.jsonl" "flow ticket claim 42"
expect_rc "...and claiming it again is not stopped" 0 othook s10 "$WORK/ot-claimed.jsonl" "flow ticket claim 41"
otx "$WORK/ot-small.jsonl" 60000 41
expect_rc "a session with a small context is not stopped (the context of its last response, not a subagent's)" 0 \
  othook s11 "$WORK/ot-small.jsonl" "flow ticket claim 42"
otx "$WORK/ot-brief.jsonl" 300000
expect_in "a big context from other work (a brief, a plan) counts too" 'did other work before and carries ~300k' \
  othook s12 "$WORK/ot-brief.jsonl" "flow ticket claim 42"
expect_rc "other commands run" 0 othook s13 "$WORK/ot-big.jsonl" "flow ticket show 42"
expect_rc "...also one that only mentions a claim" 0 othook s14 "$WORK/ot-big.jsonl" 'flow ticket log 41 "next: flow ticket claim 42"'
expect_rc "a transcript it cannot read lets the command run" 0 othook s15 "$WORK/no-such.jsonl" "flow ticket claim 42"
expect_rc "without python3 the command runs (a nudge, not a guard)" 0 \
  env PATH="$WORK/nopy" CLAUDE_PROJECT_DIR="$OT" bash "$FLOW/scripts/one-ticket.sh" <<<"$(otjson s16 "$WORK/ot-big.jsonl" "flow ticket claim 42")"
printf 'session.one_ticket=off\n' >>"$OT/.flow/config"
expect_rc "session.one_ticket=off turns it off" 0 othook s17 "$WORK/ot-big.jsonl" "flow ticket claim 42"

# --------------------------------------------------------------------------------------------------
group "Supabase stack: production guard"
block() { expect_rc "blocks: $1" 2 flow-stack-supabase guard "$1"; }
allow() { expect_rc "allows: $1" 0 flow-stack-supabase guard "$1"; }
block "supabase db push"
block "supabase db push --linked --include-all"
allow "supabase db push --local"
allow "supabase db push --dry-run"
allow "supabase db push --db-url postgresql://postgres:postgres@127.0.0.1:54322/postgres"
block "supabase db push --db-url postgresql://x@db.abc.supabase.co:5432/postgres"
block "supabase config push"
block "supabase functions deploy send-push"
allow "supabase functions serve"
block "supabase secrets set FOO=bar"
block "supabase db query --linked -f seed.sql"
allow "supabase db query --linked --read-only -f report.sql"
allow "supabase db reset"
block "supabase db reset --linked"
block "supabase migration repair --status applied 20240101"
allow "supabase gen types typescript --linked"
allow "supabase db pull"
block "supabase storage rm ss:///bucket/x --experimental"
block "supabase projects delete abc"
block "cd supabase && FOO=1 npx -y supabase@2.0.0 db push"
block 'bash -c "supabase functions deploy x"'
block "$(printf 'echo start\nsupabase config push')"
allow 'grep -rn "supabase db push" docs/'
block "psql postgresql://postgres:pw@db.abcd.supabase.co:5432/postgres -c 'drop table x'"
allow "psql postgresql://postgres:postgres@127.0.0.1:54322/postgres"
block "curl -X DELETE https://api.supabase.com/v1/projects/abc"
block 'supabase db query "${TARGET[@]}" -f reset.sql'
allow 'supabase db query "$TARGET" --read-only "select 1"'
allow 'supabase db query --local -f "$F"'
# CLI 3.x: db query, db reset, migration up and test db default to the local stack; --remote targets production (#3).
block 'npx supabase db query "delete from t" --remote'
block "npx supabase db reset --remote"
block "npx supabase migration up --remote"
block "supabase db reset --yes --remote"
block "supabase --workdir . db reset --remote"
block "npx -y supabase@3.1.0 db reset --remote"
block "npm exec supabase -- db reset --remote"
block "node_modules/.bin/supabase db query 'drop table t' --remote"
block "npx --no supabase test db --remote=abcdefgh"
block 'supabase db query "select 1" --project-ref abcdefgh'
block "supabase seed buckets --remote"
allow 'supabase db query "select 1" --remote --read-only'
allow "supabase db dump --remote -f dump.sql"
allow "supabase migration up"
allow "supabase test db"
mkdir -p "$WORK/wrap/scripts" && printf 'run() { "$@"; }\nrun supabase projects create "$NAME" \\\n  --org x\n' >"$WORK/wrap/scripts/provision.sh"
expect_out "scan: supabase behind a wrapper function" '^scripts/provision\.sh' python3 -I "$SSTACK/scripts/guard.py" --scan "$WORK/wrap"
allow "curl https://api.supabase.com/v1/projects"
hook() { printf '%s' "$1" | bash "$SSTACK/scripts/guard.sh"; }
expect_rc "hook: blocks a Bash command" 2 hook '{"tool_name":"Bash","tool_input":{"command":"supabase db push"}}'
expect_in "hook: tells Claude not to work around it" 'Do not retry, rephrase or work around' hook '{"tool_name":"Bash","tool_input":{"command":"supabase db push"}}'
expect_rc "hook: allows everything else" 0 hook '{"tool_name":"Bash","tool_input":{"command":"git status"}}'
expect_rc "hook: blocks Supabase MCP writes" 2 hook '{"tool_name":"mcp__supabase__apply_migration","tool_input":{}}'
expect_rc "hook: blocks Supabase MCP SQL" 2 hook '{"tool_name":"mcp__claude_ai_Supabase__execute_sql","tool_input":{}}'
expect_rc "hook: allows Supabase MCP reads" 0 hook '{"tool_name":"mcp__supabase__list_tables","tool_input":{}}'
mkdir -p "$WORK/nopy"
for t in bash cat grep dirname; do ln -sf "$(command -v $t)" "$WORK/nopy/$t"; done
expect_rc "without python3 it fails closed" 2 env PATH="$WORK/nopy" bash "$SSTACK/scripts/guard.sh" <<<'{"tool_name":"Bash","tool_input":{"command":"supabase db push --local"}}'
expect_rc "...but only for supabase commands" 0 env PATH="$WORK/nopy" bash "$SSTACK/scripts/guard.sh" <<<'{"tool_name":"Bash","tool_input":{"command":"ls"}}'

# --------------------------------------------------------------------------------------------------
group "Supabase stack (fake CLI)"
mkdir -p "$WORK/sbbin"
for t in supabase deno docker psql; do cp "$REPO/tests/fakes/$t" "$WORK/sbbin/$t"; chmod +x "$WORK/sbbin/$t"; done
OLDPATH="$PATH"
export PATH="$WORK/sbbin:$PATH" FAKE_SB_LOG="$WORK/sb.log"
SB="$WORK/sbgame"
mkdir -p "$SB/scripts" && cd "$SB" && git init -q
printf 'db-push: ## Apply migrations\n\t./scripts/db.sh push\n\nreport:\n\tsupabase db query --linked --read-only -f r.sql\n' >Makefile
printf '#!/bin/sh\ncase "$1" in\n  push) supabase db push "$@" ;;\n  start) supabase start ;;\nesac\n' >scripts/db.sh
expect_out "init adds Supabase (supabase init)" 'seed   supabase/config.toml' flow init game --stack supabase
expect_out "...and guards the project's production wrappers" '^supabase\.guard=make db-push$' cat .flow/config
expect_out "...including script subcommands" '^supabase\.guard=scripts/db\.sh push$' cat .flow/config
expect_not "...but not read-only targets" 'make report' cat .flow/config
expect_out "ARCHITECTURE.md gets a backend section" '^## Backend \(Supabase\)' cat shared-specs/ARCHITECTURE.md
expect_rc "hook: blocks a guarded make target" 2 env CLAUDE_PROJECT_DIR="$SB" bash "$SSTACK/scripts/guard.sh" <<<'{"tool_name":"Bash","tool_input":{"command":"make db-push"}}'
expect_rc "hook: blocks a guarded script subcommand" 2 env CLAUDE_PROJECT_DIR="$SB" bash "$SSTACK/scripts/guard.sh" <<<'{"tool_name":"Bash","tool_input":{"command":"bash ./scripts/db.sh push"}}'
expect_rc "hook: allows the script's local subcommands" 0 env CLAUDE_PROJECT_DIR="$SB" bash "$SSTACK/scripts/guard.sh" <<<'{"tool_name":"Bash","tool_input":{"command":"./scripts/db.sh start"}}'
expect_out "session start prints the Supabase rules" '^# Stack rules \(flow-supabase\)' env CLAUDE_PROJECT_DIR="$SB" bash "$SSTACK/scripts/session-start.sh"
expect_out "doctor: guard active" 'production guard active' flow stack doctor
printf 'deploy:\n\tsupabase functions deploy\n' >>Makefile
expect_in "doctor names production commands that are not guarded yet" 'not guarded: make deploy' flow stack doctor
expect_out "verify check without functions" 'no edge functions to check' flow verify check
mkdir -p supabase/functions/hello supabase/functions/_shared && echo 'export {}' >supabase/functions/hello/index.ts
expect_out "verify check type-checks the functions" 'Check check supabase/functions/hello/index\.ts' flow verify check
expect_rc "a type error fails check" 1 env FAKE_DENO_CHECK_RC=1 flow verify check
expect_rc "verify test needs the local stack" 3 flow verify test
expect_in "...and says how to start it" 'flow stack supabase start' flow verify test
expect_rc "Docker down cannot run" 3 env FAKE_DOCKER_DOWN=1 FAKE_SB_RUNNING=1 flow verify test
export FAKE_SB_RUNNING=1
expect_out "verify test applies new migrations locally" 'applied migrations' flow verify test
expect_out "...never to production" '^supabase migration up --local$' grep 'migration' "$WORK/sb.log"
echo 'Deno.test("x", () => {})' >supabase/tests/hello_test.ts
expect_out "function tests run with deno test" '3 passed' flow verify test
expect_rc "a failing function test fails" 1 env FAKE_DENO_TEST_RC=1 flow verify test
printf 'begin;\nselect plan(1);\nselect ok(true);\nselect * from finish();\nrollback;\n' >supabase/tests/rls_test.sql
expect_out "pgTAP tests run with supabase test db" 'pgTAP: all tests passed' flow verify test
expect_out "...only the pgTAP files" '^supabase test db supabase/tests/rls_test\.sql$' grep '^supabase test' "$WORK/sb.log"
printf '\\set ON_ERROR_STOP on\nbegin;\nselect 1;\nrollback;\n' >supabase/tests/league_script.sql
expect_out "plain SQL test scripts run with psql on the local database" 'fake psql ran' flow verify test
expect_out "...against the local port" 'psql postgresql://postgres:postgres@127\.0\.0\.1:54322/postgres' grep '^psql' "$WORK/sb.log"
expect_rc "a failing SQL script fails" 1 env FAKE_SQL_RC=3 flow verify test
echo 'console.log("1 passed, 0 failed")' >supabase/tests/scripted_test.ts
expect_out "script-style tests run one by one with deno run" 'script ran: supabase/tests/scripted_test\.ts' flow verify test
expect_rc "a failing test script fails" 1 env FAKE_DENO_RUN_RC=1 flow verify test
echo "supabase.types=supabase/types.ts" >>.flow/config
echo 'old types' >supabase/types.ts
expect_rc "outdated types fail" 1 flow verify test
expect_out "flow stack supabase types regenerates them" 'wrote supabase/types\.ts' flow stack supabase types
expect_out "...then verify test passes" 'types: supabase/types\.ts is up to date' flow verify test
expect_out "build deploys nothing" 'nothing to build' flow verify build
unset FAKE_SB_RUNNING FAKE_SB_LOG
export PATH="$OLDPATH"
cd "$P"

# --------------------------------------------------------------------------------------------------
group "Flutter stack"
mkdir -p "$WORK/noflutter" "$WORK/nofl-home"
# PATH without Flutter: a folder that has it next to other tools (Homebrew's bin) is replaced by links to the others.
NOFL=$(printf '%s\n' "$PATH" | tr ':' '\n' | while IFS= read -r d; do
  if [[ -x $d/flutter ]]; then
    l="$WORK/noflutter/$(printf '%s' "$d" | tr -c 'A-Za-z0-9' _)"
    mkdir -p "$l" && ln -sf "$d"/* "$l/" && rm -f "$l/flutter" "$l/dart"; d=$l
  fi
  printf '%s\n' "$d"
done | paste -sd: -)
expect_rc "verify without Flutter cannot run" 3 env HOME="$WORK/nofl-home" FLUTTER_ROOT= PATH="$NOFL" \
  bash -c 'cd "$1" && printf "name: x\n" >pubspec.yaml && bash "$2/scripts/verify.sh" check' _ "$WORK/noflutter" "$FSTACK"

# --------------------------------------------------------------------------------------------------
group "Web stack"
WA="$WORK/webgame"; mkdir -p "$WA/src" && cd "$WA" && git init -q
expect_out "init: package.json and the browser helper" 'seed   \./tests/flow/browser\.mjs' flow init game --stack web
printf 'export const add = (a, b) => a + b;\n' >src/rules.mjs
printf "import { test } from 'node:test';\nimport assert from 'node:assert';\nimport { add } from '../src/rules.mjs';\ntest('add', () => assert.equal(add(1, 2), 3));\n" >tests/rules.test.mjs
expect_out "check: node --check of every module" 'node --check: [0-9]+ files, 0 with errors' flow verify check
printf 'export const broken = (;\n' >src/broken.mjs
expect_rc "a syntax error fails check" 1 flow verify check
rm src/broken.mjs
expect_out "test runs npm test" 'verify test: OK' flow verify test
sedi 's/add(1, 2), 3/add(1, 2), 4/' tests/rules.test.mjs
expect_rc "a failing unit test fails" 1 flow verify test
sedi 's/add(1, 2), 4/add(1, 2), 3/' tests/rules.test.mjs
expect_out "build web without a build script" 'served as it is' flow verify build
expect_out "capacitor adds an app shell" 'seed   capacitor\.config\.json' env FLOW_PROJECT_DIR="$WA" flow stack web capacitor
expect_out "...with the web build folder" '"webDir": "dist"' cat capacitor.config.json
expect_rc "an Android build without the Capacitor CLI cannot run" 3 flow verify build android
if node -e 'import("'"$WSTACK"'/templates/tests/flow/browser.mjs").then(m => process.exit(m.findChromium() ? 0 : 1))' &&
  npm i -D --no-audit --no-fund playwright-core >/dev/null 2>&1; then
  printf '<!doctype html><title>t</title><h1 id="coins">Coins: 20</h1>\n' >index.html
  cat >tests/ui.mjs <<'UI'
import { launch, phone, screenshot } from './flow/browser.mjs';
const browser = await launch();
const page = await browser.newPage(phone);
await page.goto(new URL('../index.html', import.meta.url).href);
if ((await page.textContent('#coins')) !== 'Coins: 20') { console.error('wrong coins'); process.exit(1); }
await screenshot(page, '1-home');
await browser.close();
UI
  node -e 'const fs=require("fs");const p=JSON.parse(fs.readFileSync("package.json"));p.scripts["test:ui"]="node tests/ui.mjs";fs.writeFileSync("package.json",JSON.stringify(p,null,2))'
  expect_out "UI tests run in a real browser and list the screenshot" '^screenshot: test-output/screenshots/1-home\.png$' flow verify test
  expect_out "doctor names the browser" 'ok    Chromium for UI tests' flow stack doctor
  mkdir -p playtests && echo "web.screenshots=playtests" >>.flow/config
  sedi "s|await screenshot(page, '1-home');|await screenshot(page, '1-home'); await page.screenshot({ path: 'playtests/own.png' });|" tests/ui.mjs
  expect_out "screenshots in the project's own folder are listed too" '^screenshot: playtests/own\.png$' flow verify test
else
  skip "browser UI tests (no Chromium or no npm registry here)"
fi
cd "$P"

# --------------------------------------------------------------------------------------------------
group "Adopting an existing project"
X="$WORK/existing"
mkdir -p "$X/lib" "$X/test" "$X/supabase/migrations" "$X/docs" && cd "$X" && git init -q
printf 'name: x\ndependencies:\n  flutter:\n    sdk: flutter\n' >pubspec.yaml
touch lib/main.dart test/widget_test.dart supabase/config.toml supabase/migrations/1_init.sql
printf '{"scripts": {"test": "node tests/all.mjs"}, "dependencies": {"three": "1", "@capacitor/core": "6"}}\n' >package.json
echo '{}' >capacitor.config.json
printf 'analyze: ## Static analysis\n\tflutter analyze\n\ntest: ## Run tests\n\tflutter test\n\ndb-push:\n\tsupabase db push\n' >Makefile
printf '# Game\nA game.\n' >README.md
printf -- '- [ ] one\n- [x] two\n- [ ] three\n' >TODO.md
echo "x" >docs/design.md
git add -A && git commit -qm existing
out=$(flow adopt detect 2>&1)
for want in '^- flutter: pubspec\.yaml \(1 Dart files in lib/, 1 tests\) - (no )?flow-flutter plugin' \
  '^- web: package\.json \(@capacitor/core three\)' '^- capacitor: capacitor\.config\.json' \
  '^- supabase: supabase/ \(1 migrations' '^- TODO\.md \(3 lines\)' 'TODO\.md: 3 list items, 2 open checkboxes' \
  '^  analyze  Static analysis' '^  test: node tests/all\.mjs' '^- make db-push  -- '; do
  if grep -qE -- "$want" <<<"$out"; then ok "adopt detect: /$want/"; else bad "adopt detect: /$want/" "$out"; fi
done
expect_rc "adopt detect changes nothing" 0 test -z "$(git status --porcelain)"
flow init game >/dev/null 2>&1
expect_not "init in an existing repo adds no * text=auto (would renormalize CRLF files)" '^\* text=auto$' cat .gitattributes
cd "$P"

# --------------------------------------------------------------------------------------------------
group "Milestones and next"
cd "$P"
later=$(flow ticket new "Later feature" --feature F03 2>/dev/null | grep -oE '^#[0-9]+' | tr -d '#')
sooner=$(flow ticket new "Sooner feature" --feature F01 2>/dev/null | grep -oE '^#[0-9]+' | tr -d '#')
expect_rc "tickets were created ($later in M2, $sooner in M1)" 0 test -n "$later" -a -n "$sooner"
expect_out "list filters by milestone" "^#$later +todo +F03 +M2 .*Later feature" flow ticket list M2
expect_not "...leaving other milestones out" "Sooner feature" flow ticket list M2
expect_out "...and counts within it" '^-- 0/1 done in M2$' flow ticket list --milestone M2
expect_out "the list runs in milestone order" "Sooner feature(.|\n)*Later feature" bash -c 'flow ticket list | tr "\n" " "'
expect_out "next spec candidates: M1 before M2" "Sooner feature.*(.|\n)*Later feature" bash -c 'flow ticket next spec | tr "\n" " "'
expect_out "next spec in one milestone, with feature and milestone" "^next: #$later Later feature  \[F03, M2\]" flow ticket next spec M2
expect_out "next still prints both lines" '^Next to spec: ' flow ticket next
expect_out "milestone summary: one line per milestone" '^M2 +0/1 +\[-{20}\] +0%  1 todo' flow ticket milestone
expect_out "one milestone: tickets by state" 'Todo \(needs a spec\):' flow ticket milestone M2
expect_out "...and what is next in it" "^Next to spec: +#$later Later feature" flow ticket milestone m2
expect_out "an empty milestone says so" '^M9: no tickets' flow ticket milestone M9
expect_not "template placeholders are not shown as feature names" '<!--' flow ticket milestone M1
expect_out "slash commands exist" 'flow ticket next spec' cat "$FLOW/commands/next.md"
expect_out "...and the milestone view" 'flow ticket milestone' cat "$FLOW/commands/milestone.md"

# --------------------------------------------------------------------------------------------------
group "Subagent models"
cd "$P"
expect_rc "no setting: nothing printed (the agent's own model)" 0 test -z "$(flow model architect)"
expect_out "the list shows the defaults" '^architect +opus \(default\)$' flow model
echo "model.architect=Sonnet" >>.flow/config
expect_out "a project picks the architect's model" '^sonnet$' flow model architect
expect_out "...shown in the list" '^architect +sonnet$' flow model
expect_rc "unknown agents are refused" 1 flow model designer
echo "model.reviewer=gpt-5" >>.flow/config
expect_rc "unknown models are refused" 1 flow model reviewer
expect_in "doctor flags them" 'unknown model in .flow/config' flow doctor --quick
sedi '/^model\./d' .flow/config
for c in spec health research; do
  expect_out "/flow:$c passes the configured model" 'flow model (architect|reviewer|auditor|researcher)' cat "$FLOW/commands/$c.md"
done
sedi '/^model\./d' .flow/config
expect_out "/flow:implement passes the model flow review prepare names" 'Reviewer model:' cat "$FLOW/commands/implement.md"
# The designer commands that write or re-sync design docs, data and tickets run on Opus: the architect builds on them.
for c in kickoff adopt plan refresh; do
  expect_out "/flow:$c runs on Opus" '^model: opus$' cat "$FLOW/commands/$c.md"
done

# --------------------------------------------------------------------------------------------------
group "Usage (fake Claude Code transcripts)"
cd "$P"
export CLAUDE_CONFIG_DIR="$WORK/claude-config"
expect_rc "no transcripts: cannot run" 3 flow usage
expect_in "...and says where it looked" 'No Claude Code transcripts' flow usage
TD="$CLAUDE_CONFIG_DIR/projects/$(git rev-parse --show-toplevel | sed 's/[^A-Za-z0-9]/-/g')"
mkdir -p "$TD/s1/subagents" "$TD-old"
python3 - "$TD" <<'PY'
import json, sys, os
d = sys.argv[1]
def w(path, rows):
    with open(path, "w") as f:
        for r in rows: f.write(json.dumps(r) + "\n")
def user(ts, text): return {"type": "user", "timestamp": ts, "message": {"role": "user", "content": text}}
def cmd(ts, name, args): return user(ts, f"<command-message>{name}</command-message> <command-name>/{name}</command-name> <command-args>{args}</command-args>")
def resp(ts, mid, model, usage, content=None):
    return {"type": "assistant", "timestamp": ts, "requestId": "r" + mid,
            "message": {"id": mid, "model": model, "usage": usage, "content": content or [{"type": "text", "text": "x"}]}}
def tool(ts, mid, model, tid, name, inp):
    return resp(ts, mid, model, {"input_tokens": 0, "output_tokens": 0}, [{"type": "tool_use", "id": tid, "name": name, "input": inp}])
def result(ts, tid, content): return {"type": "user", "timestamp": ts, "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": tid, "content": content}]}}
opus = {"input_tokens": 1000, "output_tokens": 1000, "cache_read_input_tokens": 1000000, "cache_creation_input_tokens": 100000,
        "cache_creation": {"ephemeral_5m_input_tokens": 0, "ephemeral_1h_input_tokens": 100000}}
big = resp("2026-11-20T10:01:00Z", "m1", "claude-opus-5-5", opus)
def hook(text): return {"type": "attachment", "attachment": {"type": "hook_success", "hookName": "SessionStart:startup",
                                                             "hookEvent": "SessionStart", "content": text}}
w(os.path.join(d, "s1.jsonl"), [
    hook("# Flow workflow rules (flow plugin)\n\nRules.\n\nflow plugin versions: flow 0.28.0\n\n## Setup check (core)"),
    hook("# Stack rules (flow-demo)\nflow plugin versions: flow-demo 0.9.1\nRules."),
    user("2026-11-20T09:59:00Z", "hello"),
    cmd("2026-11-20T10:00:00Z", "flow:implement", "3"),
    big, big,  # Claude Code logs one response once per content block: count it once
    tool("2026-11-20T10:02:00Z", "m2", "claude-opus-5-5", "t1", "Bash", {"command": "flow verify test"}),
    result("2026-11-20T10:02:30Z", "t1", "v" * 2000),
    tool("2026-11-20T10:03:00Z", "m3", "claude-opus-5-5", "t2", "Read", {"file_path": "shots/3-hud.png"}),
    result("2026-11-20T10:03:10Z", "t2", [{"type": "image", "source": {"type": "base64", "media_type": "image/png", "data": "AA=="}}]),
    tool("2026-11-20T10:04:00Z", "m4", "claude-opus-5-5", "t3", "Bash", {"command": "flow ticket show 3"}),
    result("2026-11-20T10:04:10Z", "t3", [{"type": "text", "text": "s" * 500}]),
    tool("2026-11-20T10:04:20Z", "m4c", "claude-opus-5-5", "t3c", "Bash", {"command": "flow ticket context 3"}),
    result("2026-11-20T10:04:30Z", "t3c", [{"type": "text", "text": "c" * 300}]),
    tool("2026-11-20T10:05:00Z", "m5", "claude-opus-5-5", "t4", "Agent", {"subagent_type": "flow:reviewer"}),
    resp("2026-11-20T10:06:00Z", "m6", "<synthetic>", {"input_tokens": 99, "output_tokens": 99}),
    cmd("2026-11-21T10:00:00Z", "flow:spec", "4"),
    resp("2026-11-21T10:01:00Z", "m7", "claude-opus-5-5", {"input_tokens": 0, "output_tokens": 50000}),
    resp("2026-11-21T10:02:00Z", "m8", "claude-mystery-9", {"input_tokens": 10, "output_tokens": 10}),
    {"type": "cost-state", "sessionId": "s1", "totalCostUSD": 2.50},
])
w(os.path.join(d, "s1", "subagents", "agent-a1.jsonl"), [
    resp("2026-11-20T10:05:10Z", "a1", "claude-sonnet-5-5", {"input_tokens": 0, "output_tokens": 10000, "cache_read_input_tokens": 500000}),
])
with open(os.path.join(d, "s1", "subagents", "agent-a1.meta.json"), "w") as f:
    json.dump({"agentType": "flow:reviewer", "toolUseId": "t4"}, f)
os.makedirs(d + "-loop", exist_ok=True)
w(os.path.join(d + "-loop", "s3.jsonl"), [hook("flow plugin versions: flow 0.28.0"), cmd("2026-11-23T10:00:00Z", "flow:implement", "6"),
    resp("2026-11-23T10:01:00Z", "l3", "claude-opus-5-5", {"input_tokens": 0, "output_tokens": 10000})])
w(os.path.join(d + "-loop", "s4.jsonl"), [hook("flow plugin versions: flow 0.27.0"),
    {"type": "attachment", "attachment": {"type": "prompt_snapshot", "systemPrompt": ["You are Claude Code.", "This is an unattended run started by flow loop: nobody reads this session."]}},
    cmd("2026-11-24T10:00:00Z", "flow:implement", "7"),
    resp("2026-11-24T10:01:00Z", "l4", "claude-opus-5-5", {"input_tokens": 0, "output_tokens": 20000})])
w(os.path.join(d + "-loop", "s5.jsonl"), [cmd("2026-11-25T10:00:00Z", "flow:implement", "8"),
    resp("2026-11-25T10:01:00Z", "l5", "claude-opus-5-5", {"input_tokens": 0, "output_tokens": 5000})])
w(os.path.join(d + "-old", "s0.jsonl"), [cmd("2026-11-01T10:00:00Z", "flow:implement", "1"),
    resp("2026-11-01T10:01:00Z", "o1", "claude-opus-5-5", {"input_tokens": 0, "output_tokens": 1000})])
# One session that goes from ticket to ticket (opus output: 10k = $0.20; sonnet: 10k = $0.10).
out = lambda k: {"input_tokens": 0, "output_tokens": k * 1000}
os.makedirs(os.path.join(d + "-split", "s6", "subagents"), exist_ok=True)
w(os.path.join(d + "-split", "s6.jsonl"), [
    cmd("2026-11-26T10:00:00Z", "flow:brief", ""),
    resp("2026-11-26T10:01:00Z", "b1", "claude-opus-5-5", out(10)),
    tool("2026-11-26T10:02:00Z", "b2", "claude-opus-5-5", "c1", "Bash", {"command": "flow ticket claim 10"}),
    resp("2026-11-26T10:03:00Z", "b3", "claude-opus-5-5", out(25)),
    tool("2026-11-26T10:04:00Z", "b4", "claude-opus-5-5", "c2", "Bash", {"command": "flow ticket claim 11"}),
    resp("2026-11-26T10:05:00Z", "b5", "claude-opus-5-5", out(5)),
    tool("2026-11-26T10:06:00Z", "b6", "claude-opus-5-5", "c3", "Agent", {"subagent_type": "flow:architect"}),
    tool("2026-11-26T10:07:00Z", "b7", "claude-opus-5-5", "c4", "Agent", {"subagent_type": "flow:reviewer"}),
    cmd("2026-11-26T11:00:00Z", "flow:implement", "13"),
    resp("2026-11-26T11:02:00Z", "b9", "claude-opus-5-5", out(5)),
    tool("2026-11-26T11:03:00Z", "b10", "claude-opus-5-5", "c6", "Agent", {"subagent_type": "flow:researcher"}),
    tool("2026-11-26T11:04:00Z", "b8", "claude-opus-5-5", "c5", "Bash", {"command": "flow ticket claim 14"}),
    resp("2026-11-26T11:05:00Z", "b11", "claude-opus-5-5", out(10)),
])
def agent(name, tid, rows):
    w(os.path.join(d + "-split", "s6", "subagents", f"agent-{name}.jsonl"), rows)
    with open(os.path.join(d + "-split", "s6", "subagents", f"agent-{name}.meta.json"), "w") as f:
        json.dump({"agentType": "flow:" + name, "toolUseId": tid}, f)
agent("architect", "c3", [tool("2026-11-26T10:06:10Z", "x1", "claude-sonnet-5-5", "d1", "Bash", {"command": "flow ticket show 11"}),
    tool("2026-11-26T10:06:20Z", "x2", "claude-sonnet-5-5", "d2", "Write", {"file_path": "/p/.ticket-drafts/12-spec.md"}),
    resp("2026-11-26T10:06:30Z", "x3", "claude-sonnet-5-5", out(10))])
agent("reviewer", "c4", [tool("2026-11-26T10:07:10Z", "y1", "claude-sonnet-5-5", "e1", "Read", {"file_path": "C:\\p\\.ticket-drafts\\11-review-input.md"}),
    resp("2026-11-26T10:07:20Z", "y2", "claude-sonnet-5-5", out(20))])
agent("researcher", "c6", [tool("2026-11-26T11:03:10Z", "z1", "claude-sonnet-5-5", "f1", "Bash", {"command": "flow ticket show 12"}),
    resp("2026-11-26T11:03:20Z", "z2", "claude-sonnet-5-5", out(10))])
# Claude Code's own totals: saved when a session exits, adding up across resumes; a resume that starts a new
# count (startTime); spending after the last saved total; a session that never saved one.
os.makedirs(d + "-saved", exist_ok=True)
def saved(start, total): return {"type": "cost-state", "sessionId": "s7", "startTime": start, "totalCostUSD": total}
w(os.path.join(d + "-saved", "s7.jsonl"), [cmd("2026-11-27T10:00:00Z", "flow:implement", "20"),
    resp("2026-11-27T10:01:00Z", "v1", "claude-opus-5-5", out(30)), saved(1000, 0.66),
    resp("2026-11-27T10:30:00Z", "v2", "claude-opus-5-5", out(20)), saved(1000, 1.10),
    resp("2026-11-27T11:00:00Z", "v3", "claude-opus-5-5", out(25)), saved(2000, 0.55),
    resp("2026-11-27T12:00:00Z", "v4", "claude-opus-5-5", out(10))])
w(os.path.join(d + "-saved", "s8.jsonl"), [cmd("2026-11-28T10:00:00Z", "flow:implement", "21"),
    resp("2026-11-28T10:01:00Z", "v5", "claude-opus-5-5", out(10))])
PY
mkdir -p "$TD--claude-worktrees-wt"
python3 -c 'import json,sys; open(sys.argv[1],"w").write(json.dumps({"type":"user","timestamp":"2026-11-22T10:00:00Z","message":{"content":"<command-name>/flow:implement</command-name> <command-args>5</command-args>"}})+"\n"+json.dumps({"type":"assistant","timestamp":"2026-11-22T10:01:00Z","message":{"id":"w1","model":"claude-opus-5-5","usage":{"input_tokens":0,"output_tokens":5000}}})+"\n")' "$TD--claude-worktrees-wt/s2.jsonl"
# opus: 1000 x $4 + 1000 x $20 + 1M cache reads x $0.20 + 100k 1h writes x $8 = $1.024; reviewer (sonnet):
# 10k x $10 + 500k x $0.10 = $0.15; spec: 50k x $20 = $1.00; worktree run: 5k x $20 = $0.10
expect_out "a run per flow command, its response counted once" '/flow:implement +#3 +hand +\$1\.17 +\$1\.02 opus' flow usage
expect_out "...with images, verify and ticket show and context output" '/flow:implement +#3 .* 1 +2\.0k +0\.8k ' flow usage
expect_out "...and its subagent with model and cost" 'reviewer\(sonnet\) \$0\.15' flow usage
expect_out "a later command starts a new run" '/flow:spec +#4 +hand +\$1\.00' flow usage
expect_out "runs in the project's worktrees count" '/flow:implement +#5 +hand +\$0\.10' flow usage
expect_not "another project with a longer name does not" '#1 ' flow usage
expect_out "the total" 'Total \$2\.27 in 3 run' flow usage
expect_out "...checked against Claude Code's own total (calls outside the transcript)" \
  "Check: Claude Code's own total for the same calls is \\\$2\.50, 13% more than flow usage counts there \(\\\$2\.17\)" flow usage
expect_out "...naming what it has no total for" "Not in the check: \\\$0\.10 .*1 session\(s\) never saved one" flow usage
expect_out "responses of unknown models are named" '1 response\(s\) from models without a price' flow usage
expect_out "per ticket" '^#3 +\$1\.17 +\$1\.02 +1 +2\.0k +0\.8k  implement; reviewer\(sonnet\) \$0\.15' flow usage --by ticket
expect_out "per session, with how it ran and the flow version its session-start text named" '^s1 +2026-11-20 +hand +flow 0\.28\.0 +\$2\.17 +\$2\.50' flow usage --by session
expect_out "--ticket keeps one ticket" '^#4 ' flow usage --ticket 4 --by ticket
expect_not "...and only that one" '#3' flow usage --ticket 4
expect_out "--since leaves out older runs" '/flow:implement +#5' flow usage --since 2026-11-22
expect_not "...all of them" '#3|#4' flow usage --since 2026-11-22
expect_out "a range without runs says so" 'No runs in this range' flow usage --since 2999-01-01
expect_rc "--json is valid JSON with every run" 0 python3 -c '
import json, subprocess; r = json.loads(subprocess.check_output(["flow", "usage", "--json"]))
assert [x["ticket"] for x in r] == [3, 4, 5], r
assert r[0]["images"] == 1 and r[0]["verify_chars"] == 2000 and r[0]["agents"][0]["name"] == "reviewer", r[0]'
expect_out "--dir reads another folder" '/flow:implement +#1 ' flow usage --dir "$TD-old"
mkdir -p .ticket-drafts/loop && echo '{"ticket": 6, "result": "done", "session": "s3"}' >.ticket-drafts/loop/runs.jsonl
expect_out "a session in flow loop's history (runs.jsonl) ran by the loop" '/flow:implement +#6 +loop +\$0\.20' flow usage --dir "$TD-loop"
expect_out "...and so does one with the loop's rules in its system prompt" '/flow:implement +#7 +loop +\$0\.40' flow usage --dir "$TD-loop"
expect_out "...the others by hand" '/flow:implement +#8 +hand +\$0\.10' flow usage --dir "$TD-loop"
expect_not "--via loop: only the loop's runs" '#8' flow usage --dir "$TD-loop" --via loop
expect_out "...all of them" '^\[6, 7\]$' python3 -c '
import json, subprocess, sys; print([x["ticket"] for x in json.loads(subprocess.check_output(["flow", "usage", "--json", "--via", "loop", "--dir", sys.argv[1]]))])' "$TD-loop"
expect_not "--via hand: only runs by hand" '#6|#7' flow usage --dir "$TD-loop" --via hand
expect_out "--by version: tickets, runs, loop runs, cost and the median per ticket for each flow version" \
  '^flow 0\.28\.0 +1 +1 +1 +\$0\.20 +\$0\.20 ' flow usage --dir "$TD-loop" --by version
expect_out "...one row per version" '^flow 0\.27\.0 +1 +1 +1 +\$0\.40 ' flow usage --dir "$TD-loop" --by version
expect_out "...sessions before flow 0.28.0 as unknown" '^unknown +1 +1 +0 +\$0\.10 ' flow usage --dir "$TD-loop" --by version
expect_rc "--json has how each run ran and the plugin versions of its session" 0 python3 -c '
import json, subprocess, sys; r = json.loads(subprocess.check_output(["flow", "usage", "--json", "--dir", sys.argv[1]]))
by = {x["ticket"]: x for x in r}
assert by[6]["via"] == "loop" and by[6]["versions"] == {"flow": "0.28.0"} and by[8]["via"] == "hand" and by[8]["versions"] == {}, r' "$TD-loop"
expect_rc "...and both versions of a session with a stack" 0 python3 -c '
import json, subprocess; r = json.loads(subprocess.check_output(["flow", "usage", "--json", "--ticket", "3"]))
assert r[0]["versions"] == {"flow": "0.28.0", "flow-demo": "0.9.1"}, r'
expect_out "a command without a ticket of its own takes the one it claims" '/flow:brief +#10 +hand +\$0\.70 ' flow usage --dir "$TD-split"
expect_out "...and the work on the next ticket it claims is its own row, in parentheses" '\(/flow:brief\) +#11 +hand +\$0\.30 ' flow usage --dir "$TD-split"
expect_out "a subagent counts for the ticket whose drafts it wrote (not the one it read)" \
  '^#12 +\$0\.10 +\$0\.00 .*\(brief\); architect\(sonnet\) \$0\.10$' flow usage --dir "$TD-split" --by ticket
expect_out "...or read (Windows paths too)" '^#11 +\$0\.30 .*\(brief\); reviewer\(sonnet\) \$0\.20$' flow usage --dir "$TD-split" --by ticket
expect_out "a ticket's own command keeps a subagent that only read another ticket (a dependency)" \
  '^#13 +\$0\.20 .*implement; researcher\(sonnet\) \$0\.10$' flow usage --dir "$TD-split" --by ticket
expect_out "...but when the session goes on to the next ticket, that is its own row" '\(/flow:implement\) +#14 +hand +\$0\.20 ' flow usage --dir "$TD-split"
expect_out "the check adds up Claude Code's counts (a resume that started a new one) and compares the calls up to its last total" \
  "Check: Claude Code's own total for the same calls is \\\$1\.65, 9% more than flow usage counts there \(\\\$1\.50\)" flow usage --dir "$TD-saved"
expect_out "...and names what it has no total for: spent after the last one, and sessions that never saved one" \
  'Not in the check: \$0\.40 .*1 session\(s\) never saved one' flow usage --dir "$TD-saved"
expect_out "--by session: Claude Code's total over its counts" '^s7 .* +\$1\.70 +\$1\.65$' flow usage --dir "$TD-saved" --by session
expect_out "...and - for a session that never saved one" '^s8 .* +\$0\.20 +-$' flow usage --dir "$TD-saved" --by session
rm -rf .ticket-drafts/loop
unset CLAUDE_CONFIG_DIR
# --------------------------------------------------------------------------------------------------
group "This marketplace"
expect_rc "the marketplace lists each plugin folder" 0 python3 -c '
import json, os, sys
r = sys.argv[1]; m = json.load(open(r + "/.claude-plugin/marketplace.json"))
assert sorted(p["name"] for p in m["plugins"]) == sorted(os.listdir(r + "/plugins")), m
assert all(os.path.isfile(r + "/" + p["source"] + "/.claude-plugin/plugin.json") for p in m["plugins"])' "$REPO"
rm -rf "$WORK/own-market"; mkdir -p "$WORK/own-market" && cd "$WORK/own-market" && git init -q && flow init app --stack web >/dev/null 2>&1
expect_out "init enables a stack plugin of this marketplace" '"flow-web@flowshop": true' cat .claude/settings.json
echo '{}' >.claude/settings.json; flow upgrade >/dev/null 2>&1
expect_out "...and so does upgrade" '"flow-web@flowshop": true' cat .claude/settings.json
cd "$P"

# --------------------------------------------------------------------------------------------------
echo
echo "passed $PASS, failed $FAIL, skipped $SKIP"
(( FAIL == 0 ))
