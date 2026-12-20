# Working on SolidiFi with Claude Code

Read this before changing anything. The rules themselves live in [CONTRIBUTING.md](CONTRIBUTING.md) and
[README.md](README.md) ("Rules this repo keeps"); this file says how an agent applies them, and how it reviews a diff.

## Before you change anything

- The design is one file: `docs/design/platform-v3.md`. Its section 3 is the decision log. Read the decision a change
  touches before touching it, and update that decision in place in the same change.
- Engineering choices (repo, CI, tooling) are ADRs in `docs/adr/`. Product choices are never ADRs.
- Never add a second copy of the design, a schema part, the engine or a document (`-v4`, `_new`, `engine2`). CI refuses
  it. Try ideas on a branch.
- `make test` (or `make test T=tNN`) before you say a change works. A test passes only when it exits 0 and its result
  files say true (ADR 0004). Report a failing test with its output; never call it done.

## Numbers (break these and the ledger is wrong)

- Money is an integer in minor units; scale comes from `unit.scale`. No floats for money, anywhere, including tests.
- Rounding is half-even; splits use largest remainder.
- Null is never coalesced to zero, from SQL to screen.
- Only claims, links, definitions, frozen records and approved snapshots are stored. Everything else is calculated
  on read. A cache may exist; it is never the record.

## Reviewing a diff

Use this whenever you are asked to review a change, and on your own diff before you call it ready. Claude Code's
built-in `/code-review` and `/security-review` can run first; this list is what they do not know about this repo.
(The evidence rule and the gate check below are adapted from the review checklist in garrytan/gstack, MIT licence;
see ADR 0005.)

1. **Say the kind of diff first:** docs only, CI or tooling, schema, engine, screens, or mixed.
2. **Gates first.** A gate is anything that would have made this change fail: a test, an assertion, a tolerance, a
   result file's `"pass"`, a CI step, a `check-repo.sh` rule. Flag every hunk that removes, skips, loosens or
   short-circuits one: a deleted or skipped test, a widened tolerance, a test that can no longer fail, a result file
   written before the check runs, an exception swallowed, a CI step made optional. A gate change is the owner's call,
   never fixed silently, even when the commit message says it was measured.
3. **Ledger rules next:** floats for money, coalesced nulls, a new stored derived value, a write that bypasses the
   append-only claims or the gateway, a rounding rule other than half-even, a preparer able to approve, an agent able
   to post rather than propose.
4. **Then ordinary defects:** SQL built by string formatting, read-then-write races without a constraint, a new enum
   or status value not handled by every consumer (read the consumers outside the diff), call order around early
   returns, guards widened beyond the task.
5. **Evidence or it is not a blocker.** Each blocking finding gives `path:line`, the quoted line, and the input or path
   that triggers it. A verified defect is blocking; a guess is not a finding. One root cause is one finding.
6. **Before saying "no issues"** on a non-trivial diff, check the four easy misses: empty and special values (null vs
   zero vs missing), side effects on shared state, call order relative to returns and raises, and guard conditions that
   changed scope.

Output: `Review: N issues (X blocking, Y minor)`, then one line per issue with `path:line`, the problem and the fix.
No praise, no summary of the diff.

## Text, not pictures

Diagrams are text (fenced box drawings or tables). No images in `docs/`.
