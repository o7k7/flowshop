---
description: Answer an open question - a spec's open questions, an implementation question (Q1...), a lead point (L1...) or a decision to confirm (D1...)
argument-hint: <issue number> <spec|Q1|L1|D1...> <answer text>
---
Answer from the lead: $ARGUMENTS

1. Split it into issue number, question id (`spec`, `Q1`, `Q2`..., a lead point `L1`, `L2`... or a decision
   `D1`, `D2`...) and the answer text. If anything is missing, show the open questions from
   `shared-specs/OPEN-QUESTIONS.md` (run `flow ticket questions` first) and ask which one I mean.
2. Run `flow ticket answer <N> <id> "<answer text>"`. For a decision, `ok` confirms it as it is; any other
   text changes it, and later tickets follow my answer.
3. For a spec answer, offer to run `/flow:spec <N>` so the architect applies it. For a changed decision, say
   what the command printed about the ticket's code (fix it on its branch, or plan a ticket). Otherwise say
   how many questions are still open.
