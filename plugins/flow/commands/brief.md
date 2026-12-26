---
description: Fill in shared-specs/BRIEF.md with the lead (interview, or from a source document)
argument-hint: "[source document, e.g. shared-specs/brief-source.pdf]"
---
Read `${CLAUDE_PLUGIN_ROOT}/roles/designer.md` and act as the designer. Fill in shared-specs/BRIEF.md with me (the lead).
The brief is mine: write only what I said, wrote or approved, in my words, short.
Source document (optional): $ARGUMENTS

1. Read shared-specs/BRIEF.md. A section that holds only <!-- --> placeholder comments is empty.
   If a source document is given above, or shared-specs/brief-source.md or .pdf exists, read it fully first.
2. Go through the empty or incomplete sections in this order: Pitch, Player fantasy, Similar products,
   Platform & session, Core loop, Features, Milestones, Art & tone, Monetization, Constraints & non-goals.
   Similar products is optional: names, and per product what I like and what I dislike about it.
   With a source document: draft each section from it (condense, keep my wording), show the draft, and
   ask only about what the source leaves open or contradicts. Without one: ask at most 3 short questions
   (offer 2-3 concrete options when that helps me decide), then show the section text.
   Either way, wait for OK or corrections before writing. Do one section per message.
3. After my OK, write that section into BRIEF.md, replacing its placeholder comments.
4. Features: keep the table format | ID | Feature | Milestone | Priority | Notes | with IDs F01, F02...
   and milestones M1, M2... (fit them to the stack's Phases: `flow stack rules`). Propose rows from
   my answers; I confirm, edit or delete them.
5. Never touch "## Open questions".
6. When done, summarize the brief in 5 lines, list details from the source that did not fit the brief
   (they stay available in the source for /flow:kickoff), and suggest /flow:kickoff (which also researches
   the similar products).
