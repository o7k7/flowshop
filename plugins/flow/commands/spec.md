---
description: Write the technical spec for a ticket (GitHub issue) with the flow:architect subagent
argument-hint: <issue number>
---
Ticket: #$ARGUMENTS

1. Run `flow ticket show $ARGUMENTS`. If its status is not `todo` or `spec`, stop and tell me.
2. If it is `todo`, run `flow ticket set $ARGUMENTS spec`.
3. Run `flow ticket branch $ARGUMENTS`, so contract, data and ARCHITECTURE.md changes land on the ticket's
   branch, not on `main`. It merges the default branch in when an earlier spec left the branch behind; if it
   says the merge conflicts, stop and tell me the parts it lists. If it refuses because of uncommitted changes,
   show them to me and stop.
4. Use the `flow:architect` subagent to spec ticket $ARGUMENTS. Start it with the model `flow model architect` prints, if it prints one (otherwise the agent's own model). On a rerun after the lead answered the
   spec's open questions, it applies the answers instead of writing the spec again: if this session's
   architect wrote the spec, continue that same agent (SendMessage to its agent id) with the answers, so
   it keeps everything it read; otherwise start it with a prompt that starts "Apply mode for #$ARGUMENTS".
5. If the architect changed files, commit them on the ticket branch with the message
   `Spec for <ticket title> (#$ARGUMENTS)` (ending with the attribution line from the session's instructions)
   and push with `flow ticket push`, so whoever implements the ticket starts from them.
6. Run `flow ticket spec-done $ARGUMENTS`. Show me the architect's summary and that command's line. Do not
   implement anything and never run `flow ticket approve` yourself.
   - Open questions listed: ask me to answer them. When I answer here in chat, first save the answers on the
     issue (`flow ticket answer $ARGUMENTS spec "1) ... 2) ..."`), then give them to the architect
     (step 4: continue it, or apply mode) and run this step again.
   - It went to `ready` (the project approves specs automatically: `spec.approval=auto`): tell me it is ready
     to implement (`/flow:implement $ARGUMENTS`), unreviewed by the lead.
   - Otherwise: tell me to review the spec on the issue and run `/flow:approve $ARGUMENTS`.
