# Stack rules (flow-supabase)

Supabase backend: Postgres (migrations, row level security, SQL functions) and Deno edge functions.
Usually the second stack of a project, next to the frontend stack.

## Production is off limits
- A guard blocks every command that changes the hosted project: db push, config push, functions deploy,
  secrets, storage writes, SQL on the linked database (only `--read-only` queries are allowed), project
  and account changes, psql against the hosted database, and the project's own wrappers listed as
  `supabase.guard=` in .flow/config. Never retry, rephrase or work around a block.
- When a ticket needs a production change, the implement summary lists the exact commands in order
  (e.g. migrations to push, functions to deploy, secrets to set). The lead runs them after the review.
- A new script or Makefile target that changes production gets a `supabase.guard=` line in .flow/config
  in the same change (`flow stack supabase guard-scan` lists them).

## Layout
- `supabase/migrations/`: one new file per change (`supabase migration new <name>`). Never edit or delete a
  migration that is on main: production has applied it. Fix mistakes with a new migration.
- `supabase/functions/<name>/index.ts`: edge functions; shared code in `supabase/functions/_shared/`.
- `supabase/tests/`: database tests (pgTAP `.sql`) and function tests (`*_test.ts`, `deno test`).
- `supabase/seed.sql`: local test data only (never production data).
- Generated client types (`supabase.types=<file>` in .flow/config): regenerate with
  `flow stack supabase types` after every schema change and commit them with it.

## Data
- Game data stays with the frontend stack's data file; the database holds player state. Tables that
  mirror balance data are filled by a migration or seed from that file, never typed in by hand.

## Rules (non-negotiable)
- Row level security on every table, with policies for each operation the clients use; a table without
  policies is unreachable for clients, which is the safe default.
- Clients use the anon key and the user's session. The service role key only inside edge functions,
  read from env, never in client code, logs or migrations.
- Server authority: amounts, prices, timers and rewards are computed in SQL functions or edge functions,
  never trusted from the client. Timers are timestamps compared with `now()` on the server.
- Edge functions validate every input (types, ranges, ownership via `auth.uid()`), return clear errors,
  and keep secrets in env (`supabase/functions/.env` locally, never committed).
- Migrations are idempotent where possible (`if not exists`) and safe on existing data (no destructive
  change without a ticket that says so and a data plan).

## Testing (local stack only)
- `flow verify check`: deno check of the edge functions. `flow verify test`: needs the local stack
  (`flow stack supabase start`); applies new migrations, runs database and function tests, checks types.
- Every ticket that changes the schema or a function adds tests: RLS (another user cannot read or
  change the row), validation, exploit cases (negative amounts, replays, acting for another user).

## Review checklist (stack)
- table without RLS or with a policy that lets one user reach another user's rows
- service role key in client code; secrets in code, logs or migrations
- client-supplied amounts, prices or timestamps trusted by SQL or functions
- an edited or deleted migration that is already on main; destructive change without a data plan
- edge function input not validated; errors that leak internals
- schema changed without regenerated types; new production script without a supabase.guard line
